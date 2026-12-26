import Foundation
import Shared

/// What agents see of the tools. None of them ever returns a secret: those reach programs only through `run`.
enum Tools {
    static let instructions = """
        \(Product.name) gives your shell commands passwords, API keys and tokens from the person's 1Password, without you seeing them. \
        Use it whenever a task needs a secret. Find the items, ask for access to all of them at once, then run your command with:
        \(command) run --secret NAME=op://vault/item/field -- <command>
        The secret is in the variable NAME for that command and hidden in its output. The person approves on this Mac. \
        If they refuse, talk to them instead of trying another way.
        """

    static let list: JSON = [
        [
            "name": "search_items", "title": "Search 1Password items",
            "description": "Find items by title, vault, website or tag. Every word must match. Returns names and references, never secrets.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "One or more words, e.g. \"stripe test\""],
                    "vault": ["type": "string", "description": "Only this vault, by name or ID"],
                ],
                "required": ["query"], "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "show_item", "title": "Show an item without its secrets",
            "description": "List an item's fields with their references, without values.",
            "inputSchema": ["type": "object", "properties": ["item": item], "required": ["item"], "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "request_access", "title": "Ask to use items",
            "description": """
                Ask the person to let your commands use these items. Opens an approval window on their Mac and waits for up to two minutes. \
                Returns each item's fields and the command that uses them. Name every item the task needs, and only those.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "items": ["type": "array", "items": item, "minItems": 1, "maxItems": 20],
                    "reason": ["type": "string", "description": "What you will use them for, in one short sentence in the person's language. They see it in the window."],
                ],
                "required": ["items", "reason"], "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
        ],
    ]

    private static let item: JSON = ["type": "string", "description": "op://vault/item, a title or an ID"]

    /// The full path, since the command is not on every shell's search path.
    private static let command = {
        let path = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? Product.command
        return path.wholeMatch(of: /[A-Za-z0-9_.\/-]+/) != nil ? path : "'" + path.replacing("'", with: "'\\''") + "'"
    }()

    /// Nil when there is no such tool. Throws `Failure` with words for the agent.
    static func run(_ name: String, _ arguments: JSON, _ call: Call) throws -> String? {
        switch name {
        case "search_items":
            let words = arguments["query"]?.string?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
            guard !words.isEmpty else { throw Failure(message: "query needs at least one word") }
            guard case .found(let found, let more, let unreadable) = try call.send(.search(words: words, vault: arguments["vault"]?.string))
            else { throw Failure.unexpected }
            if found.isEmpty { return nothingFound(unreadable) }
            return text(found) + (more > 0 ? "\(more) more; add a word or a vault\n" : "")

        case "show_item":
            guard let item = arguments["item"]?.string.flatMap(ItemQuery.init) else { throw Failure(message: "item needs op://vault/item, a title or an ID") }
            guard case .outline(let outline) = try call.send(.show(item)) else { throw Failure.unexpected }
            return text(outline)

        case "request_access":
            let named = arguments["items"]?.array ?? []
            let items = named.compactMap { $0.string.flatMap(ItemQuery.init) }
            guard !items.isEmpty, items.count == named.count else { throw Failure(message: "items needs a list of op://vault/item, titles or IDs") }
            guard case .granted(let what, let outlines) = try call.send(.access(items, reason: arguments["reason"]?.string)) else { throw Failure.unexpected }
            return "Allowed. \(what)\n\n" + outlines.map(text).joined(separator: "\n") + "\nUse a field in a command:\n\(command) run --secret NAME=<reference> -- <command>\n"

        default: return nil
        }
    }
}
