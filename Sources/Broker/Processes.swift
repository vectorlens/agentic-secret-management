import Darwin
import Foundation
import Security
import Shared

/// A process by number and start time, both from the kernel, since numbers are used again.
public struct ProcessName: Hashable, Codable {
    public var pid: pid_t
    public var started: UInt64

    public init?(_ pid: pid_t) {
        guard let info = information(pid) else { return nil }
        (self.pid, started) = (pid, info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
    }

    var isRunning: Bool { ProcessName(pid) == self }
}

func information(_ pid: pid_t) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
}

func workingFolder(_ pid: pid_t) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    return text(&info.pvi_cdir.vip_path)
}

/// The process at the other end of a socket. The token stays with that one process, unlike its number.
struct Peer {
    var token: audit_token_t
    var pid: pid_t { pid_t(bitPattern: token.val.5) }

    init?(of socket: Int32) {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return nil }
        self.token = token
    }

    /// The hash that covers all of the running program's code, or nil when something has tampered with it.
    var codeHash: Data? {
        var code: SecCode?
        let data = withUnsafeBytes(of: token) { Data($0) }
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess,
            let code, SecCodeCheckValidity(code, [], nil) == errSecSuccess
        else { return nil }
        var file: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file else { return nil }
        return hash(file)
    }
}

/// Whether a running program's signature is intact and meets a requirement, written in Apple's code signing language.
func isSigned(_ pid: pid_t, _ requirement: String) -> Bool {
    var parsed: SecRequirement?
    var code: SecCode?
    guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed,
        SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code
    else { return false }
    return SecCodeCheckValidity(code, [], parsed) == errSecSuccess
}

/// Code hash of the program at the other end of a socket.
public func codeHash(ofPeer socket: Int32) -> Data? { Peer(of: socket)?.codeHash }

/// The hash of a program on disk.
public func codeHash(ofFile path: String) -> Data? {
    var file: SecStaticCode?
    guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &file) == errSecSuccess, let file,
        SecStaticCodeCheckValidity(file, [], nil) == errSecSuccess
    else { return nil }
    return hash(file)
}

private func hash(_ file: SecStaticCode) -> Data? {
    var information: CFDictionary?
    guard SecCodeCopySigningInformation(file, [], &information) == errSecSuccess else { return nil }
    return (information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
}

/// Path and arguments as the kernel keeps them, without the environment.
func argumentBytes(_ pid: pid_t) -> [UInt8] {
    var name = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [] }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return [] }
    var left = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }) + 1
    var end = 4
    while end < size, left > 0 {
        while end < size, bytes[end] != 0 { end += 1 }
        while end < size, bytes[end] == 0 { end += 1 }
        left -= 1
    }
    return Array(bytes[4..<end])
}

/// Where a process's descriptor leads.
enum Destination: Equatable {
    case file(String)
    case terminal
    /// The kernel's name for the other end of a pipe or a socket.
    case channel(UInt64)
    case other

    init(_ descriptor: Int32, of pid: pid_t) {
        self = .other
        for open in descriptors(of: pid) where open.proc_fd == descriptor {
            switch Int32(open.proc_fdtype) {
            case PROX_FDTYPE_VNODE:
                var info = vnode_fdinfowithpath()
                guard read(descriptor, pid, PROC_PIDFDVNODEPATHINFO, &info) else { return }
                let isDevice = info.pvip.vip_vi.vi_stat.vst_mode & S_IFMT == S_IFCHR
                let path = text(&info.pvip.vip_path)
                self = isDevice ? (path == "/dev/null" ? .other : .terminal) : .file(path)
            case PROX_FDTYPE_PIPE:
                var info = pipe_fdinfo()
                if read(descriptor, pid, PROC_PIDFDPIPEINFO, &info) { self = .channel(info.pipeinfo.pipe_peerhandle) }
            case PROX_FDTYPE_SOCKET:
                var info = socket_fdinfo()
                if read(descriptor, pid, PROC_PIDFDSOCKETINFO, &info), info.psi.soi_family == AF_UNIX {
                    self = .channel(info.psi.soi_proto.pri_un.unsi_conn_so)
                }
            default: return
            }
        }
    }
}

/// Whether a process itself reads from this end of a pipe or a socket.
func holds(_ channel: UInt64, _ pid: pid_t) -> Bool {
    channel != 0 && descriptors(of: pid).contains { open in
        switch Int32(open.proc_fdtype) {
        case PROX_FDTYPE_PIPE:
            var info = pipe_fdinfo()
            return read(open.proc_fd, pid, PROC_PIDFDPIPEINFO, &info) && info.pipeinfo.pipe_handle == channel
        case PROX_FDTYPE_SOCKET:
            var info = socket_fdinfo()
            return read(open.proc_fd, pid, PROC_PIDFDSOCKETINFO, &info) && info.psi.soi_so == channel
        default: return false
        }
    }
}

private func descriptors(of pid: pid_t) -> [proc_fdinfo] {
    let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard size > 0 else { return [] }
    // Room for some that open in between.
    var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 32)
    let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &list, Int32(list.count * MemoryLayout<proc_fdinfo>.stride))
    return Array(list.prefix(max(0, Int(used)) / MemoryLayout<proc_fdinfo>.stride))
}

private func read<T>(_ descriptor: Int32, _ pid: pid_t, _ flavor: Int32, _ info: inout T) -> Bool {
    let size = Int32(MemoryLayout<T>.size)
    return withUnsafeMutablePointer(to: &info) { proc_pidfdinfo(pid, descriptor, flavor, $0, size) } == size
}

private func text<T>(_ characters: inout T) -> String {
    withUnsafeBytes(of: &characters) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}
