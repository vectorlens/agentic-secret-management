import Darwin
import Foundation
import Shared

func run(_ program: [String], _ arguments: inout Arguments) -> Never {
    var secrets: [Variable] = []
    var environment = ProcessInfo.processInfo.environment
    while let file = arguments.option("--env-file") {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { fail("cannot read \(file)") }
        do {
            let parsed = try parseEnvFile(text)
            secrets += parsed.secrets
            environment.merge(parsed.plain) { $1 }
        } catch { fail("\(file): line \((error as? EnvFileError)?.line ?? 0) is not NAME=value or NAME=op://vault/item/field", 2) }
    }
    while let text = arguments.option("--secret") {
        let parts = text.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil, let reference = Reference(parts[1])
        else { fail("--secret takes NAME=op://vault/item/field", 2) }
        secrets.append(Variable(name: parts[0], reference: reference))
    }
    arguments.finish()
    if let extra = arguments.rest.first { fail("unexpected \(extra); the command goes after --", 2) }
    guard !secrets.isEmpty else { fail("name at least one --secret or an --env-file with op:// references", 2) }
    let path = locate(program[0], in: environment["PATH"] ?? "/usr/bin:/bin")
    guard case .values(let values) = ask(.run(program: path, secrets)), values.count == secrets.count else { unexpected() }
    for (secret, value) in zip(secrets, values) { environment[secret.name] = value }
    exit(runMasked(path, program, environment, values))
}

private func locate(_ program: String, in path: String) -> String {
    if program.contains("/") { return program }
    for folder in path.split(separator: ":") where access("\(folder)/\(program)", X_OK) == 0 { return "\(folder)/\(program)" }
    fail("there is no command \(program)", 127)
}

nonisolated(unsafe) private var child: pid_t = 0

private func runMasked(_ path: String, _ arguments: [String], _ environment: [String: String], _ secrets: [String]) -> Int32 {
    var out: [Int32] = [0, 0]
    var err: [Int32] = [0, 0]
    guard pipe(&out) == 0, pipe(&err) == 0 else { fail("cannot open a pipe") }
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_adddup2(&actions, out[1], 1)
    posix_spawn_file_actions_adddup2(&actions, err[1], 2)
    for descriptor in out + err { posix_spawn_file_actions_addclose(&actions, descriptor) }
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    var defaults = sigset_t()
    sigemptyset(&defaults)
    sigaddset(&defaults, SIGPIPE)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
    let argv = arguments.map { strdup($0) } + [nil]
    let envp = environment.map { strdup("\($0)=\($1)") } + [nil]
    let result = posix_spawn(&child, path, &actions, &attributes, argv, envp)
    guard result == 0 else { fail("cannot run \(path): \(String(cString: strerror(result)))", 126) }
    for number in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] { signal(number) { kill(child, $0) } }
    close(out[1])
    close(err[1])

    let streams = DispatchGroup()
    for (source, target) in [(out[0], Int32(1)), (err[0], Int32(2))] {
        streams.enter()
        Thread.detachNewThread {
            defer { streams.leave() }
            var masker = Masker(secrets: secrets)
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = read(source, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                // A reader that went away must stop the program too, as it would without us.
                guard (try? Wire.write(masker.feed(Array(buffer[..<count])), to: target)) != nil else { break }
            }
            _ = try? Wire.write(masker.finish(), to: target)
            close(source)
        }
    }
    var status: Int32 = 0
    while waitpid(child, &status, 0) < 0, errno == EINTR {}
    // Waits for whatever the program left running with its output still open, or its last words would be lost.
    streams.wait()
    let number = status & 0x7f
    return number == 0 ? (status >> 8) & 0xff : 128 + number
}
