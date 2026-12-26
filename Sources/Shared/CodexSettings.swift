import Foundation

/// Whether Codex's settings start this command for us. Reads only the form that `codex mcp add` writes: any other looks
/// like no entry, and adding it again fixes that.
public func hasCodexEntry(_ settings: String, command: String) -> Bool {
    let lines = settings.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard let start = lines.firstIndex(of: "[mcp_servers.\(Product.command)]") else { return false }
    let entry = lines[(start + 1)...].prefix { !$0.hasPrefix("[") }
    return entry.contains("command = \"\(command)\"") && !entry.contains("enabled = false")
}
