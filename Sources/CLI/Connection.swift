import Darwin
import Foundation
import Shared

func unexpected() -> Never { fail("the app gave an unexpected answer; is it a different version?") }

/// Sends one request and waits, also while the person decides.
func ask(_ request: Request) -> Reply {
    let connection = connected()
    defer { close(connection) }
    do {
        Wire.setTimeout(connection, seconds: 5)
        try Wire.send(request, to: connection)
        // Longer than the app's own deadlines together: 1Password's question and then ours.
        Wire.setTimeout(connection, seconds: 330)
        let reply = try Wire.receive(Reply.self, from: connection, limit: 64 << 20)
        if case .refused(let message) = reply { fail(message) }
        return reply
    } catch {
        fail("the app did not answer")
    }
}

private func connected() -> Int32 {
    var folder = Folder.standard
    #if DEBUG
    if let test = ProcessInfo.processInfo.environment["KEYCHAPERONE_TEST_FOLDER"] { folder = Folder(test) }
    #endif
    if let connection = attempt(folder.socket) { return connection }
    guard let app = ownApp() else { fail("\(Product.name) is not running") }
    let opener = Process()
    opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    opener.arguments = ["-g", "-j", app]
    try? opener.run()
    for _ in 0..<40 {
        usleep(250_000)
        if let connection = attempt(folder.socket) { return connection }
    }
    fail("\(Product.name) did not start; open it once and check its menu")
}

private func attempt(_ path: String) -> Int32? {
    let connection = socket(AF_UNIX, SOCK_STREAM, 0)
    _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
    if Wire.withAddress(path, { connect(connection, $0, $1) }) == 0 { return connection }
    close(connection)
    return nil
}

/// The app this command is part of, also when it was started through a link.
private func ownApp() -> String? {
    guard let path = Bundle.main.executableURL?.resolvingSymlinksInPath().path, let end = path.range(of: ".app/Contents/") else { return nil }
    return String(path[..<end.lowerBound]) + ".app"
}
