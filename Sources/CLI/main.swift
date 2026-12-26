import Darwin
import Foundation
import Shared

signal(SIGPIPE, SIG_IGN)

let usage = """
    Use secrets from 1Password without seeing them. The person approves each use on this Mac.

      \(Product.command) search [--vault <vault>] <words>     find items by title, vault, website or tag
      \(Product.command) show <item>                          list an item's fields, without values
      \(Product.command) request <item> [<item> ...]          ask once for several items you will need
      \(Product.command) run --secret NAME=op://vault/item/field [--secret ...] [--env-file <file>] -- <command>
                                                    run a command with secrets in its environment, hidden in its output
      \(Product.command) read op://vault/item/field | <command>
                                                    pass one value on; never printed into the conversation

    <item> is op://vault/item, a title or an ID. Add --json to search and show for machine-readable output.
    Ask for the items you need, not for whole vaults. After a refusal, do not retry; ask the person.

    """

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("\(Product.command): \(message)\n".utf8))
    exit(code)
}

func print(_ text: String) {
    guard (try? Wire.write(Array(text.utf8), to: 1)) != nil else { exit(1) }
}

struct Arguments {
    var rest = Array(CommandLine.arguments.dropFirst())

    mutating func flag(_ name: String) -> Bool {
        guard let index = rest.firstIndex(of: name) else { return false }
        rest.remove(at: index)
        return true
    }

    mutating func option(_ name: String) -> String? {
        if let index = rest.firstIndex(of: name) {
            guard index + 1 < rest.count else { fail("\(name) needs a value", 2) }
            defer { rest.removeSubrange(index...index + 1) }
            return rest[index + 1]
        }
        guard let index = rest.firstIndex(where: { $0.hasPrefix(name + "=") }) else { return nil }
        return String(rest.remove(at: index).dropFirst(name.count + 1))
    }

    func finish() { if let unknown = rest.first(where: { $0.hasPrefix("--") }) { fail("unknown option \(unknown)", 2) } }
}

func json<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self) + "\n"
}

/// Two columns and a reference, aligned enough to read.
func table(_ rows: [[String]]) -> String {
    guard let first = rows.first else { return "" }
    let widths = first.indices.map { column in rows.map { $0[column].count }.max() ?? 0 }
    return rows.map { row in
        row.enumerated().map { $0 == row.count - 1 ? $1 : $1.padding(toLength: widths[$0], withPad: " ", startingAt: 0) }.joined(separator: "  ")
    }.joined(separator: "\n") + "\n"
}

var arguments = Arguments()
guard let command = arguments.rest.first else { print(usage); exit(2) }
arguments.rest.removeFirst()

switch command {
case "search":
    let wantsJSON = arguments.flag("--json")
    let vault = arguments.option("--vault")
    arguments.finish()
    guard !arguments.rest.isEmpty || vault != nil else { fail("say what to look for", 2) }
    guard case .found(let found, let more, let unreadable) = ask(.search(words: arguments.rest, vault: vault)) else { unexpected() }
    if wantsJSON { print(json(found)) } else if found.isEmpty { fail("nothing found" + (unreadable > 0 ? "; this account may not read \(unreadable) of the vaults" : "")) } else { print(table(found.map { [$0.title, $0.vault, $0.reference] })) }
    if more > 0 { FileHandle.standardError.write(Data("\(more) more; add a word or --vault\n".utf8)) }

case "show":
    let wantsJSON = arguments.flag("--json")
    arguments.finish()
    guard arguments.rest.count == 1, let query = ItemQuery(arguments.rest[0]) else { fail("name one item", 2) }
    guard case .outline(let item) = ask(.show(query)) else { unexpected() }
    if wantsJSON { print(json(item)); break }
    print("\(item.title) (\(item.category), \(item.vault))\n" + item.websites.map { "website  \($0)\n" }.joined())
    print(table(item.fields.map { [$0.label, $0.type, $0.reference] }) + item.files.map { "file  \($0)\n" }.joined())

case "request":
    arguments.finish()
    let queries = arguments.rest.map { text in ItemQuery(text) ?? { fail("not an item: \(text)", 2) }() }
    guard case .granted(let what) = ask(.access(queries)) else { unexpected() }
    print(what + "\n")

case "read":
    arguments.finish()
    guard arguments.rest.count == 1, let reference = Reference(arguments.rest[0]) else { fail("give one op://vault/item/field", 2) }
    guard case .values(let values) = ask(.read(reference)), let value = values.first else { unexpected() }
    print(value)

case "run":
    guard let end = arguments.rest.firstIndex(of: "--"), end + 1 < arguments.rest.count else { fail("put the command after --", 2) }
    let program = Array(arguments.rest[(end + 1)...])
    arguments.rest = Array(arguments.rest[..<end])
    run(program, &arguments)

case "help", "--help", "-h": print(usage)
case "version", "--version": print(Product.version + "\n")
default: fail("unknown command \(command); see \(Product.command) help", 2)
}
