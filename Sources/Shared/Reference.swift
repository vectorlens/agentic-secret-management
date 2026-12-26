import Foundation

/// `op://vault/item/[section/]field`, the form people already have in their env files.
public struct Reference: Hashable, Codable {
    public var vault: String
    public var item: String
    /// Section and field, with any query, exactly as written.
    public var field: String

    public init?(_ text: String) {
        guard text.hasPrefix("op://") else { return nil }
        let parts = text.dropFirst(5).split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        (vault, item, field) = (parts[0], parts[1], parts[2])
    }

    public var text: String { "op://\(vault)/\(item)/\(field)" }
}

/// An item as an agent names it: `op://vault/item`, or only a title or an ID.
public struct ItemQuery: Hashable, Codable {
    public var vault: String?
    public var item: String

    public init(vault: String? = nil, item: String) { (self.vault, self.item) = (vault, item) }

    public init?(_ text: String) {
        guard text.hasPrefix("op://") else {
            if text.isEmpty { return nil }
            self.init(item: text)
            return
        }
        let parts = text.dropFirst(5).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        self.init(vault: parts[0], item: parts[1])
    }
}

public struct Variable: Hashable, Codable {
    public var name: String
    public var reference: Reference
    public init(name: String, reference: Reference) { (self.name, self.reference) = (name, reference) }
}

public struct EnvFileError: Error { public var line: Int }

/// Reads the `NAME=value` lines of an env file, split into references and ordinary values.
public func parseEnvFile(_ text: String) throws -> (secrets: [Variable], plain: [String: String]) {
    var secrets: [Variable] = []
    var plain: [String: String] = [:]
    for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
        guard let match = line.wholeMatch(of: /([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)/) else { throw EnvFileError(line: index + 1) }
        var value = String(match.2)
        if let quote = value.first, quote == "\"" || quote == "'", let end = value.dropFirst().firstIndex(of: quote) {
            value = String(value[value.index(after: value.startIndex)..<end])
        } else if let comment = value.range(of: " #") {
            value = value[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        if value.hasPrefix("op://") {
            guard let reference = Reference(value) else { throw EnvFileError(line: index + 1) }
            secrets.append(Variable(name: String(match.1), reference: reference))
        } else {
            plain[String(match.1)] = value
        }
    }
    return (secrets, plain)
}
