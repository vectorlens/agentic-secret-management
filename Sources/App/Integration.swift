import AppKit
import Broker
import Foundation
import Shared

/// An agent program on this Mac, reached through its own settings and, where it has one, its command. Its terminal and desktop versions share both.
final class Integration {
    struct Problem: Error { var message: String }

    /// As the approval windows and `Agent.known` call it.
    let agent: String
    let title: String
    /// Where the person finds it.
    let place: String
    let website: URL
    /// The small model that checks this agent's requests, if it can be asked without starting a conversation.
    private(set) var checker: CheckingModel?
    private let settings: String
    private let hasEntry: (Data) -> Bool
    private let way: Way
    private var seen: (changed: Date, hasEntry: Bool)?

    /// How its settings change.
    private enum Way {
        /// `bundled` is where its installers put the command, besides the usual folders.
        case command(String, add: [String], remove: [String], bundled: () -> [String])
        /// For the app with this ID, which has no command for it.
        case file(app: String, (Data, Bool) throws -> Data)
    }

    private init(agent: String, title: String, place: String, website: String, settings: String, hasEntry: @escaping (Data) -> Bool, way: Way) {
        (self.agent, self.title, self.place, self.website) = (agent, title, place, URL(string: website)!)
        (self.settings, self.hasEntry, self.way) = (home + settings, hasEntry, way)
    }

    static let all = [claude, codex, antigravity]

    /// The models that check requests while these agents are connected; all of them while none is. Nil when none of the connected has one.
    static func checkers(of connected: Set<String>) -> String? {
        let used = all.filter { connected.isEmpty || connected.contains($0.agent) }.compactMap(\.checker?.name)
        return used.isEmpty ? nil : used.joined(separator: t(" or "))
    }

    private static let claude = checked(Integration(
        agent: "Claude", title: "Claude Code", place: t("terminal and the Claude app"), website: "https://claude.com/product/claude-code", settings: "/.claude.json",
        hasEntry: { data in
            let read = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let entry = (read?["mcpServers"] as? [String: Any])?[Product.command] as? [String: Any]
            return entry?["command"] as? String == Core.command
        },
        way: .command("claude", add: ["mcp", "add", "--scope", "user", Product.command, "--", Core.command, "mcp"], remove: ["mcp", "remove", "--scope", "user", Product.command]) {
            // The desktop app keeps its own copy, by version.
            let desktop = home + "/Library/Application Support/Claude/claude-code"
            let versions = ((try? FileManager.default.contentsOfDirectory(atPath: desktop)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            return ["\(home)/.claude/local/claude"] + versions.flatMap { ["\(desktop)/\($0)/claude.app/Contents/MacOS/claude", "\(desktop)/\($0)/claude"] }
        })) { .haiku(program: $0) }

    private static let codex = checked(Integration(
        agent: "Codex", title: "Codex", place: t("terminal and the ChatGPT app"), website: "https://developers.openai.com/codex", settings: "/.codex/config.toml",
        hasEntry: { hasCodexEntry(String(decoding: $0, as: UTF8.self), command: Core.command) },
        way: .command("codex", add: ["mcp", "add", Product.command, "--", Core.command, "mcp"], remove: ["mcp", "remove", Product.command]) {
            ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "/Applications/ChatGPT.app/Contents/Resources/codex", "/Applications/Codex.app/Contents/Resources/codex"]
        })) { .luna(program: $0, home: home) }

    private static let antigravity = Integration(
        agent: "Antigravity", title: "Antigravity", place: t("the desktop app"), website: "https://antigravity.google", settings: "/.gemini/config/mcp_config.json",
        hasEntry: { AntigravitySettings.hasEntry($0, command: Core.command) },
        way: .file(app: "com.google.antigravity") { try AntigravitySettings.changed($0, command: $1 ? Core.command : nil) })

    private static func checked(_ integration: Integration, by model: (@escaping () -> String?) -> CheckingModel) -> Integration {
        integration.checker = model { [unowned integration] in integration.find() }
        return integration
    }

    /// An open app may not notice a change to its file.
    var needsRestart: Bool { if case .file = way { true } else { false } }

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
        let missing = Problem(message: t("%@ is not on this Mac. Install it, then come back.", title))
        switch way {
        case .command(_, let add, let remove, _):
            guard let path = find() else { throw missing }
            // An entry of an earlier copy of this app may point elsewhere.
            _ = Self.run(path, remove)
            let (code, output) = Self.run(path, add)
            guard code == 0, readsEntry() else { throw Problem(message: t("%@ answered: %@", title, String(output.suffix(200)))) }
        case .file(let app, let edit):
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) != nil else { throw missing }
            try rewrite { try edit($0, true) }
        }
    }

    func removeTools() throws {
        guard readsEntry() else { return }
        switch way {
        case .command(_, _, let remove, _):
            guard let path = find() else { return }
            let output = Self.run(path, remove).output
            if readsEntry() { throw Problem(message: t("%@ answered: %@", title, String(output.suffix(200)))) }
        case .file(_, let edit): try rewrite { try edit($0, false) }
        }
    }

    /// Swaps the file for a changed one that only the person may read, since servers' keys can be in it.
    private func rewrite(_ edit: (Data) throws -> Data) throws {
        let files = FileManager.default
        // The file may be a link into a folder the person keeps their settings in.
        let path = URL(fileURLWithPath: settings).resolvingSymlinksInPath().path
        let changed: Data
        do { changed = try edit(files.fileExists(atPath: path) ? Data(contentsOf: URL(fileURLWithPath: path)) : Data()) } catch is AntigravitySettings.Unreadable {
            throw Problem(message: t("%@ has something else in %@. Correct the file, then try again.", title, settings.replacingOccurrences(of: home, with: "~")))
        }
        try files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let new = path + ".\(UUID().uuidString)"
        guard files.createFile(atPath: new, contents: changed, attributes: [.posixPermissions: 0o600]), rename(new, path) == 0 else {
            try? files.removeItem(atPath: new)
            throw Problem(message: t("%@ cannot be changed.", settings.replacingOccurrences(of: home, with: "~")))
        }
    }

    private func find() -> String? {
        guard case .command(let program, _, _, let bundled) = way else { return nil }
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
