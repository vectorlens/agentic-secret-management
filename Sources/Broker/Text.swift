import Foundation

/// One line without characters that could hide or reorder text, since agents influence what is shown.
public func line(_ text: String, limit: Int) -> String {
    let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let visible = words.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }
    let clean = String(String.UnicodeScalarView(visible))
    return clean.count > limit ? clean.prefix(limit - 1) + "…" : clean
}

/// Links can carry tokens and passwords of their own.
func bareAddress(_ text: String) -> String? {
    guard var parts = URLComponents(string: text) else { return nil }
    (parts.query, parts.fragment, parts.user, parts.password) = (nil, nil, nil, nil)
    return parts.string
}
