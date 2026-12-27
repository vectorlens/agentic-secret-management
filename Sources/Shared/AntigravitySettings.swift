import Foundation

/// Antigravity's list of MCP servers. It has no command of its own that could change it.
public enum AntigravitySettings {
    /// The file holds something other than what Antigravity writes, so it is left alone.
    public struct Unreadable: Error {}

    public static func hasEntry(_ settings: Data, command: String) -> Bool {
        guard let entry = (try? servers(settings).servers)?[Product.command] as? [String: Any] else { return false }
        return entry["command"] as? String == command && entry["disabled"] as? Bool != true
    }

    /// Everything else in the file stays. Without a command our entry goes away.
    public static func changed(_ settings: Data, command: String?) throws -> Data {
        var (all, servers) = try servers(settings)
        servers[Product.command] = command.map { ["command": $0, "args": ["mcp"]] }
        all["mcpServers"] = servers
        return try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }

    /// Antigravity starts with an empty file.
    private static func servers(_ settings: Data) throws -> (all: [String: Any], servers: [String: Any]) {
        if settings.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return ([:], [:]) }
        guard let all = try? JSONSerialization.jsonObject(with: settings) as? [String: Any] else { throw Unreadable() }
        guard let servers = all["mcpServers"] else { return (all, [:]) }
        guard let servers = servers as? [String: Any] else { throw Unreadable() }
        return (all, servers)
    }
}
