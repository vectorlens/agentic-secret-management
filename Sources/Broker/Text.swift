import Foundation

/// One line without characters that could hide or reorder text, since agents influence what is shown.
public func line(_ text: String, limit: Int) -> String {
    let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let visible = words.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }
    let clean = String(String.UnicodeScalarView(visible))
    return clean.count > limit ? clean.prefix(limit - 1) + "…" : clean
}

/// Only where an address leads. The rest can be a secret: a token in the path of a webhook, a password before the host.
func site(ofAddress text: String) -> String? {
    guard let parts = URLComponents(string: text.contains("://") ? text : "https://" + text), let scheme = parts.scheme, let host = parts.host, !host.isEmpty else { return nil }
    return "\(scheme)://\(host)" + (parts.port.map { ":\($0)" } ?? "")
}
