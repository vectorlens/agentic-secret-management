import Broker
import Foundation
import Shared

/// An agent program on this Mac, reached through its own settings and command. Its terminal and desktop versions share both.
final class Integration {
    struct Problem: Error { var message: String }

    /// As the approval windows and `Agent.known` call it.
    let agent: String
    let title: String
    let website: URL
    private let settings: String
    private let hasEntry: (Data) -> Bool
    private let add: [String]
    private let remove: [String]
    private let program: String
    /// Where its installers put it, besides the usual folders.
    private let bundled: () -> [String]
    private var seen: (changed: Date, hasEntry: Bool)?

    private init(
        agent: String, title: String, website: String, settings: String, hasEntry: @escaping (Data) -> Bool, add: [String], remove: [String], program: String, bundled: @escaping () -> [String]
    ) {
        (self.agent, self.title, self.website, self.settings, self.hasEntry) = (agent, title, URL(string: website)!, home + settings, hasEntry)
        (self.add, self.remove, self.program, self.bundled) = (add, remove, program, bundled)
    }

    static let all = [claude, codex]

    /// The small model that checks this agent's requests.
    var checker: CheckingModel { agent == "Codex" ? .luna(program: find, home: home) : .haiku(program: find) }

    /// The models that check requests while these agents are connected; all of them while none is.
    static func checkers(of connected: Set<String>) -> String {
        let used = all.filter { connected.isEmpty || connected.contains($0.agent) }
        return used.map(\.checker.name).joined(separator: t(" or "))
    }

    private static let claude = Integration(
        agent: "Claude", title: "Claude Code", website: "https://claude.com/product/claude-code", settings: "/.claude.json",
        hasEntry: { data in
            let read = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let entry = (read?["mcpServers"] as? [String: Any])?[Product.command] as? [String: Any]
            return entry?["command"] as? String == Core.command
        },
        add: ["mcp", "add", "--scope", "user", Product.command, "--", Core.command, "mcp"], remove: ["mcp", "remove", "--scope", "user", Product.command], program: "claude",
        bundled: {
            // The desktop app keeps its own copy, by version.
            let desktop = home + "/Library/Application Support/Claude/claude-code"
            let versions = ((try? FileManager.default.contentsOfDirectory(atPath: desktop)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            return ["\(home)/.claude/local/claude"] + versions.flatMap { ["\(desktop)/\($0)/claude.app/Contents/MacOS/claude", "\(desktop)/\($0)/claude"] }
        })

    private static let codex = Integration(
        agent: "Codex", title: "Codex", website: "https://developers.openai.com/codex", settings: "/.codex/config.toml",
        hasEntry: { hasCodexEntry(String(decoding: $0, as: UTF8.self), command: Core.command) },
        add: ["mcp", "add", Product.command, "--", Core.command, "mcp"], remove: ["mcp", "remove", Product.command], program: "codex",
        bundled: {
            ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "/Applications/ChatGPT.app/Contents/Resources/codex", "/Applications/Codex.app/Contents/Resources/codex"]
        })

    /// Whether new conversations have our tools. For the main thread. The file can be large, so it is read again only after a change.
    var hasTools: Bool {
        guard let changed = (try? FileManager.default.attributesOfItem(atPath: settings))?[.modificationDate] as? Date else { return false }
        if let seen, seen.changed == changed { return seen.hasEntry }
        let found = readsEntry()
        seen = (changed, found)
        return found
    }

    private func readsEntry() -> Bool { FileManager.default.contents(atPath: settings).map(hasEntry) ?? false }

    /// Adds our tools for every project. Takes a few seconds.
    func addTools() throws {
        guard let path = find() else { throw Problem(message: t("%@ is not on this Mac. Install it, then come back.", title)) }
        // An entry of an earlier copy of this app may point elsewhere.
        _ = Self.run(path, remove)
        let (code, output) = Self.run(path, add)
        guard code == 0, readsEntry() else { throw Problem(message: t("%@ answered: %@", title, String(output.suffix(200)))) }
    }

    func removeTools() throws {
        guard readsEntry(), let path = find() else { return }
        let output = Self.run(path, remove).output
        if readsEntry() { throw Problem(message: t("%@ answered: %@", title, String(output.suffix(200)))) }
    }

    private func find() -> String? {
        let usual = ["\(home)/.local/bin/", "/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + program }
        if let found = (usual + bundled()).first(where: Self.isProgram) { return found }
        // Installed in a place only the person's shell knows.
        let (code, output) = Self.run("/bin/zsh", ["-lic", "command -v \(program)"])
        let path = output.split(separator: "\n").last.map(String.init) ?? ""
        return code == 0 && Self.isProgram(path) ? path : nil
    }

    fileprivate static func isProgram(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    fileprivate static func run(_ program: String, _ arguments: [String]) -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: home)
        // Node, which some copies of these programs need, is often in one of these.
        process.environment = ProcessInfo.processInfo.environment.merging(["PATH": "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]) { $1 }
        // Not a pipe: something the person's shell starts in the background would keep it open.
        let path = "\(NSTemporaryDirectory())agentic-secret-management-\(UUID().uuidString)"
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

private let home = NSHomeDirectory()
