import Darwin
import Foundation
import Shared

func unexpected() -> Never { fail(Failure.unexpected.message) }

struct Failure: Error {
    var message: String
    static let unexpected = Failure(message: "the app gave an unexpected answer; is it a different version?")
}

func ask(_ request: Request) -> Reply {
    do { return try Call().send(request) } catch let failure as Failure { fail(failure.message) } catch { unexpected() }
}

/// One request to the app. The app closes its question to the person when the call is cancelled.
final class Call {
    private let lock = NSLock()
    private var connection: Int32?
    private(set) var isCancelled = false

    /// Also waits while the person decides. Throws only `Failure`.
    func send(_ request: Request) throws -> Reply {
        let connection = try connected()
        lock.lock()
        self.connection = connection
        if isCancelled { shutdown(connection, SHUT_RDWR) }
        lock.unlock()
        defer {
            lock.lock()
            self.connection = nil
            close(connection)
            lock.unlock()
        }
        do {
            Wire.setTimeout(connection, seconds: 5)
            try Wire.send(request, to: connection)
            // Longer than the app's own deadlines together: 1Password's question and then ours.
            Wire.setTimeout(connection, seconds: 330)
            let reply = try Wire.receive(Reply.self, from: connection, limit: 64 << 20)
            if case .refused(let message) = reply { throw Failure(message: message) }
            return reply
        } catch let failure as Failure { throw failure } catch { throw Failure(message: "the app did not answer") }
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        isCancelled = true
        if let connection { shutdown(connection, SHUT_RDWR) }
    }
}

private func connected() throws -> Int32 {
    var folder = Folder.standard
    #if DEBUG
    if let test = ProcessInfo.processInfo.environment["CHAPERONE_TEST_FOLDER"] { folder = Folder(test) }
    #endif
    if let connection = try attempt(folder.socket) { return connection }
    let notSetUp = Failure(message: "\(Product.name) is not set up yet. Ask the person to finish the steps in its window, then try again")
    guard let app = ownApp() else { throw isSetUp(folder) ? Failure(message: "\(Product.name) is not running") : notSetUp }
    let opener = Process()
    opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    opener.arguments = isSetUp(folder) ? ["-g", "-j", app] : ["-g", app]
    try? opener.run()
    // Until then the app takes no requests, but it has just opened the window with the steps.
    guard isSetUp(folder) else { throw notSetUp }
    for _ in 0..<40 {
        usleep(250_000)
        if let connection = try attempt(folder.socket) { return connection }
    }
    throw Failure(message: "\(Product.name) did not start; ask the person to open it once and check its menu")
}

private func isSetUp(_ folder: Folder) -> Bool {
    guard let settings = FileManager.default.contents(atPath: folder.settings) else { return false }
    return (try? JSONDecoder().decode(JSON.self, from: settings))?["account"]?.string != nil
}

/// Nil when nothing answers there.
private func attempt(_ path: String) throws -> Int32? {
    let connection = socket(AF_UNIX, SOCK_STREAM, 0)
    _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
    if Wire.withAddress(path, { connect(connection, $0, $1) }) == 0 { return connection }
    let reason = errno
    close(connection)
    // What a sandbox answers. The app itself never refuses this way.
    guard reason != EPERM else {
        throw Failure(message: "the sandbox this command runs in blocks \(Product.name). Ask for permission to run this one command outside the sandbox")
    }
    return nil
}

/// The app this command is part of, also when it was started through a link.
private func ownApp() -> String? {
    guard let path = Bundle.main.executableURL?.resolvingSymlinksInPath().path, let end = path.range(of: ".app/Contents/") else { return nil }
    return String(path[..<end.lowerBound]) + ".app"
}
