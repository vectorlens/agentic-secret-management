import Darwin
import Foundation

public enum WireError: Error { case closed, tooLarge, timedOut, system(Int32) }

/// Messages with their length in front, four bytes, little-endian.
public enum Wire {
    public static func send<T: Encodable>(_ message: T, to descriptor: Int32) throws {
        let body = try JSONEncoder().encode(message)
        try write(withUnsafeBytes(of: UInt32(body.count).littleEndian) { Array($0) } + Array(body), to: descriptor)
    }

    public static func receive<T: Decodable>(_ type: T.Type, from descriptor: Int32, limit: Int = 1 << 20) throws -> T {
        try JSONDecoder().decode(type, from: frame(from: descriptor, limit: limit))
    }

    public static func frame(from descriptor: Int32, limit: Int) throws -> Data {
        let length = try read(4, from: descriptor).reversed().reduce(0) { $0 << 8 | Int($1) }
        guard length <= limit else { throw WireError.tooLarge }
        return Data(try read(length, from: descriptor))
    }

    public static func write(_ bytes: [UInt8], to descriptor: Int32) throws {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw WireError.system(errno) }
            sent += count
        }
    }

    private static func read(_ count: Int, from descriptor: Int32) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            let got = bytes[received...].withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if got < 0, errno == EINTR { continue }
            if got < 0, errno == EAGAIN { throw WireError.timedOut }
            guard got > 0 else { throw WireError.closed }
            received += got
        }
        return bytes
    }

    public static func setTimeout(_ socket: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(socket, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    /// Nil when the path does not fit in a socket address.
    public static func withAddress<T>(_ path: String, _ use: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { use($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}
