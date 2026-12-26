import Foundation
import Shared

func json<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self) + "\n"
}

/// Columns aligned enough to read, the last one left as it is.
private func table(_ rows: [[String]]) -> String {
    guard let first = rows.first else { return "" }
    let widths = first.indices.map { column in rows.map { $0[column].count }.max() ?? 0 }
    return rows.map { row in
        row.enumerated().map { $0 == row.count - 1 ? $1 : $1.padding(toLength: widths[$0], withPad: " ", startingAt: 0) }.joined(separator: "  ")
    }.joined(separator: "\n") + "\n"
}

func text(_ found: [Found]) -> String { table(found.map { [$0.title, $0.vault, $0.reference] }) }

func text(_ item: Outline) -> String {
    "\(item.title) (\(item.category), \(item.vault))\n" + item.websites.map { "website  \($0)\n" }.joined()
        + table(item.fields.map { [$0.label, $0.type, $0.reference] }) + item.files.map { "file  \($0)\n" }.joined()
}

func nothingFound(_ unreadable: Int) -> String {
    "nothing found" + (unreadable > 0 ? "; this account may not read \(unreadable) of the vaults" : "")
}
