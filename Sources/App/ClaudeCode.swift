import Foundation
import Shared

/// Claude Code's own settings and command, which both its terminal and desktop versions use.
enum ClaudeCode {
    struct Problem: Error { var message: String }

    private static let settings = NSHomeDirectory() + "/.claude.json"
    private static var seen: (changed: Date, isConnected: Bool)?

    /// Whether new conversations have our tools. For the main thread. The file can be large, so it is read again only after a change.
    static var isConnected: Bool {
        guard let changed = (try? FileManager.default.attributesOfItem(atPath: settings))?[.modificationDate] as? Date else { return false }
        if let seen, seen.changed == changed { return seen.isConnected }
        let isConnected = hasEntry()
        seen = (changed, isConnected)
        return isConnected
    }

    private static func hasEntry() -> Bool {
        let read = FileManager.default.contents(atPath: settings).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let entry = (read?["mcpServers"] as? [String: Any])?[Product.command] as? [String: Any]
        return entry?["command"] as? String == Core.command
    }

    /// Adds our tools for every project. Takes a few seconds.
    static func connect() throws {
        guard let claude = find() else { throw Problem(message: t("Claude Code is not on this Mac. Install it, then come back.")) }
        // An entry of an earlier copy of this app may point elsewhere.
        _ = run(claude, ["mcp", "remove", "--scope", "user", Product.command])
        let (code, output) = run(claude, ["mcp", "add", "--scope", "user", Product.command, "--", Core.command, "mcp"])
        guard code == 0, hasEntry() else { throw Problem(message: t("Claude Code answered: %@", String(output.suffix(200)))) }
    }

    static var isInstalled: Bool { find() != nil }

    private static func find() -> String? {
        let home = NSHomeDirectory()
        let usual = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
        // The desktop app keeps its own copy, by version.
        let desktop = home + "/Library/Application Support/Claude/claude-code"
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: desktop)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        let bundled = versions.flatMap { ["\(desktop)/\($0)/claude.app/Contents/MacOS/claude", "\(desktop)/\($0)/claude"] }
        if let found = (usual + bundled).first(where: isProgram) { return found }
        // Installed in a place only the person's shell knows.
        let (code, output) = run("/bin/zsh", ["-lic", "command -v claude"])
        let path = output.split(separator: "\n").last.map(String.init) ?? ""
        return code == 0 && isProgram(path) ? path : nil
    }

    private static func isProgram(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    private static func run(_ program: String, _ arguments: [String]) -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        // Node, which some copies of Claude Code need, is often in one of these.
        process.environment = ProcessInfo.processInfo.environment.merging(["PATH": "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]) { $1 }
        // Not a pipe: something the person's shell starts in the background would keep it open.
        let path = "\(NSTemporaryDirectory())keychaperone-\(UUID().uuidString)"
        FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        defer { try? FileManager.default.removeItem(atPath: path) }
        guard let output = FileHandle(forWritingAtPath: path) else { return (-1, "") }
        (process.standardOutput, process.standardError, process.standardInput) = (output, output, FileHandle.nullDevice)
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        // An interactive shell takes no notice of a polite request.
        let timeout = DispatchWorkItem { kill(process.processIdentifier, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        process.waitUntilExit()
        timeout.cancel()
        let data = FileManager.default.contents(atPath: path) ?? Data()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
