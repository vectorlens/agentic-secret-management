import Darwin
import Foundation
import Shared

/// Accepts connections until the socket fails, each on its own thread. `serve` closes its connection.
func acceptConnections(at path: String, _ serve: @escaping (Int32) -> Void) throws {
    unlink(path)
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
    // The folder is closed to others already.
    guard Wire.withAddress(path, { bind(listener, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(listener, 64) == 0 else { throw WireError.system(errno) }
    while true {
        let connection = accept(listener, nil, nil)
        if connection < 0 {
            if errno == EINTR || errno == ECONNABORTED { continue }
            // Too many open files passes as calls finish.
            if errno == EMFILE || errno == ENFILE { usleep(200_000); continue }
            throw WireError.system(errno)
        }
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        _ = fcntl(connection, F_SETNOSIGPIPE, 1)
        Thread.detachNewThread { serve(connection) }
    }
}
