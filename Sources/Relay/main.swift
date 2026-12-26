import Broker
import Darwin
import Foundation
import Shared

// The browser starts this program and talks to it over standard input and output. It copies bytes to the app
// and back without looking at them, and ends when either side does.

signal(SIGPIPE, SIG_IGN)
var path = Folder.standard.browserSocket
var app = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
#if DEBUG
if let test = ProcessInfo.processInfo.environment["CHAPERONE_TEST_FOLDER"] { (path, app) = (Folder(test).browserSocket, nil) }
#endif

let connection = socket(AF_UNIX, SOCK_STREAM, 0)
guard Wire.withAddress(path, { connect(connection, $0, $1) }) == 0 else { exit(1) }
// Keys taken from a page go this way, so another program listening in the app's place must not get them.
if let app { guard let expected = codeHash(ofFile: app), codeHash(ofPeer: connection) == expected else { exit(1) } }

func copy(from source: Int32, to target: Int32) {
    var buffer = [UInt8](repeating: 0, count: 64 << 10)
    while true {
        let count = read(source, &buffer, buffer.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0, (try? Wire.write(Array(buffer[..<count]), to: target)) != nil else { exit(0) }
    }
}

Thread.detachNewThread { copy(from: connection, to: 1) }
copy(from: 0, to: connection)
