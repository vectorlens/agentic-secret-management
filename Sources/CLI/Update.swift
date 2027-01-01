import Darwin
import Foundation
import Shared

/// The file this process runs. An update of the app puts another one in its place, and the app answers only that one.
struct OwnProgram {
    private struct Version: Equatable {
        var device: dev_t, file: ino_t, size: off_t, seconds: Int, nanoseconds: Int

        init?(_ path: String) {
            var found = stat()
            guard stat(path, &found) == 0 else { return nil }
            (device, file, size) = (found.st_dev, found.st_ino, found.st_size)
            (seconds, nanoseconds) = (found.st_mtimespec.tv_sec, found.st_mtimespec.tv_nsec)
        }
    }

    private let path: String
    private let started: Version

    init?() {
        guard let path = Bundle.main.executableURL?.path, let version = Version(path) else { return nil }
        (self.path, started) = (path, version)
    }

    var isReplaced: Bool { Version(path).map { $0 != started } ?? false }

    /// Goes on as the new version in the same process, so the client keeps its connection. Returns only when that failed.
    func restart(_ arguments: [String], unread: [UInt8]) {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return }
        defer { close(ends[0]) }
        // Nobody reads yet, so what does not fit must not be waited for.
        _ = fcntl(ends[1], F_SETFL, O_NONBLOCK)
        let isHandedOver = (try? Wire.write(unread, to: ends[1])) != nil
        close(ends[1])
        guard isHandedOver else { return }
        var words = ([path] + arguments + ["--unread", String(ends[0])]).map { strdup($0) } + [nil]
        execv(path, &words)
        words.forEach { free($0) }
    }
}

/// Like `readLine`, but what was read ahead can be handed over.
struct Lines {
    private(set) var unread: [UInt8]

    init(unreadIn handedOver: Int32?) {
        unread = []
        guard let handedOver else { return }
        while let more = Self.read(handedOver) { unread += more }
        close(handedOver)
    }

    mutating func next() -> String? {
        var searched = 0
        while true {
            if let end = unread[searched...].firstIndex(of: 10) {
                defer { unread.removeFirst(end + 1) }
                return String(decoding: unread[..<end], as: UTF8.self)
            }
            searched = unread.count
            guard let more = Self.read(0) else {
                defer { unread = [] }
                return unread.isEmpty ? nil : String(decoding: unread, as: UTF8.self)
            }
            unread += more
        }
    }

    private static func read(_ descriptor: Int32) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count < 0, errno == EINTR { continue }
            return count > 0 ? Array(bytes[..<count]) : nil
        }
    }
}
