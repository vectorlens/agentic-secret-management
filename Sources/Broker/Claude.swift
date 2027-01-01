import Foundation
import Shared

extension Agent {
    /// Claude Code, on its own and inside the desktop app.
    public static let claude: Agent = {
        var agent = Agent(name: "Claude", team: "Q6L2SF6YDW")
        agent.describe = { addSession(to: &$0, home: NSHomeDirectory()) }
        agent.isTranscript = { $0.firstMatch(of: /\/tasks\/[^\/]+\.output$/) != nil }
        return agent
    }()
}

private struct SessionFile: Decodable {
    var sessionId: String
    /// The desktop app's own id.
    var hostSessionId: String?
    var name: String?
    /// Milliseconds.
    var startedAt: Double
}

func addSession(to caller: inout Caller, home: String) {
    guard let data = FileManager.default.contents(atPath: "\(home)/.claude/sessions/\(caller.process.pid).json"),
        let file = try? JSONDecoder().decode(SessionFile.self, from: data),
        // Older than the process: left behind by another one that had the same number.
        file.startedAt / 1000 >= Double(caller.process.started) / 1_000_000 - 5
    else { return }
    if let name = appTitle(file.hostSessionId, home: home) ?? file.name { caller.title = line(name, limit: 80) }
    if let id = file.hostSessionId, id.wholeMatch(of: /local_[0-9a-f-]+/) != nil { caller.link = "claude://code/\(id)" }
    (caller.task, caller.step) = context(session: file.sessionId, home: home)
}

/// The title shown in the desktop app, which can differ from the one Claude Code keeps.
private func appTitle(_ id: String?, home: String) -> String? {
    struct Record: Decodable { var title: String? }
    guard let id, id.wholeMatch(of: /[0-9A-Za-z_-]+/) != nil else { return nil }
    let root = home + "/Library/Application Support/Claude/claude-code-sessions"
    func children(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).map { path + "/" + $0 } }
    return children(root).flatMap(children).lazy.compactMap { FileManager.default.contents(atPath: "\($0)/\(id).json") }
        .compactMap { try? JSONDecoder().decode(Record.self, from: $0).title }.first
}

private struct TranscriptLine: Decodable {
    struct Origin: Decodable { var kind: String }
    struct Message: Decodable { var content: Content }
    struct Input: Decodable { var command: String?; var description: String?; var reason: String? }
    struct Block: Decodable { var name: String?; var text: String?; var input: Input? }
    enum Content: Decodable {
        case text(String)
        case blocks([Block])
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) { self = .text(text) } else { self = .blocks(try container.decode([Block].self)) }
        }
    }
    var origin: Origin?
    var message: Message
}

/// The person's last message and the agent's current step.
func context(session: String, home: String) -> (task: String?, step: String?) {
    guard session.wholeMatch(of: /[0-9A-Za-z-]+/) != nil else { return (nil, nil) }
    let projects = home + "/.claude/projects"
    let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []
    guard let path = folders.map({ "\(projects)/\($0)/\(session).jsonl" }).first(where: FileManager.default.isReadableFile),
        let file = FileHandle(forReadingAtPath: path)
    else { return (nil, nil) }
    defer { try? file.close() }
    let size = (try? file.seekToEnd()) ?? 0
    var data = Data()
    var task: String?
    // Long agent work can sit between two messages from the person, yet a call must not wait for the whole history.
    for tail: UInt64 in [8 << 20, 64 << 20] {
        try? file.seek(toOffset: size > tail ? size - tail : 0)
        guard let read = try? file.readToEnd() else { return (nil, nil) }
        data = read
        task = lastLine(in: data, with: "\"kind\":\"human\"") { entry in
            guard entry.origin?.kind == "human" else { return nil }
            return switch entry.message.content {
            case .text(let text): ownWords(text)
            case .blocks(let blocks): ownWords(blocks.compactMap(\.text).joined(separator: "\n"))
            }
        }
        if task != nil || size <= tail { break }
    }
    // Only the newest part: an older command is not the one running now.
    let step = lastLine(in: data.suffix(1 << 20), with: "\"type\":\"tool_use\"") { entry in
        guard case .blocks(let blocks) = entry.message.content else { return nil }
        let ours = blocks.last { $0.input?.command?.contains(Product.command) ?? $0.name?.contains(Product.command) ?? false }
        // Empty rather than nil for a call without words, or an older call's words would be taken for it.
        return ours.map { $0.input?.description ?? $0.input?.reason ?? "" }
    }
    return (task.map { line($0, limit: 400) }, step.flatMap { $0.isEmpty ? nil : line($0, limit: 200) })
}

/// Without what the message quotes or the apps add to it, which the agent or a stranger may have written.
/// Pasted text counts when there is nothing else, since then it is what the person asked for.
private func ownWords(_ text: String) -> String? {
    let message = text.replacing(/(?s)<!--.*?-->|<system-reminder>.*?<\/system-reminder>/, with: "\n")
    let own = message.replacing(/(?s)<pasted_content\b.*?<\/pasted_content[^>]*>/, with: "\n")
        .split(whereSeparator: \.isNewline).filter { !$0.drop(while: \.isWhitespace).hasPrefix(">") }.joined(separator: "\n")
    return [own, message.replacing(/<\/?pasted_content[^>]*>/, with: " ")].first { !$0.allSatisfy(\.isWhitespace) }
}

/// Searches from the end, so that only a few lines of a long transcript are ever decoded.
private func lastLine(in data: Data, with marker: String, _ read: (TranscriptLine) -> String?) -> String? {
    let marker = Data(marker.utf8)
    var end = data.endIndex
    while let found = data.range(of: marker, options: .backwards, in: data.startIndex..<end) {
        let start = data[..<found.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex
        let stop = data[found.upperBound...].firstIndex(of: 10) ?? data.endIndex
        if let entry = try? JSONDecoder().decode(TranscriptLine.self, from: data[start..<stop]), let text = read(entry) { return text }
        end = start
    }
    return nil
}
