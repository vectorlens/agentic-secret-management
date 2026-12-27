import Foundation
import Shared
import os

public struct Entry: Codable {
    public enum Outcome: String, Codable {
        /// Covered by an earlier answer, or nothing secret was involved.
        case passed
        case approved, denied, unanswered
        /// Stopped by a rule before anyone was asked.
        case stopped
        case failed
    }
    public var id = UUID().uuidString
    public var at = Date()
    public var caller: Caller
    public var action: Action
    public var vaults: [String] = []
    public var items: [String] = []
    /// The program that got the secrets from `run`.
    public var program: String?
    /// The page, for what was done in the browser.
    public var address: String?
    public var outcome = Outcome.failed
    /// What the person agreed to, when asked.
    public var consent: String?
    public var note: String?

    /// Not the warning itself, which can repeat what the person wrote.
    static let warned = "shown with a warning"
}

/// One file a day, kept for two weeks. Holds names, never values, and not what the person wrote: a message can hold a password.
public final class Journal {
    private let folder: String
    private let lock = NSLock()
    private let log = Logger(subsystem: Product.identifier, category: "journal")

    public init(folder: String) throws {
        self.folder = folder
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func add(_ entry: Entry) {
        var entry = entry
        entry.caller.task = nil
        lock.lock()
        defer { lock.unlock() }
        let path = "\(folder)/\(day(entry.at)).jsonl"
        if access(path, F_OK) != 0 { prune(before: day(entry.at.addingTimeInterval(-14 * 86400))) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let file = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard file >= 0 else { return log.error("cannot open the journal: \(errno)") }
        defer { close(file) }
        do { try Wire.write(Array(try encoder.encode(entry)) + [10], to: file) } catch { log.error("cannot write the journal: \(errno)") }
    }

    /// Oldest first. A line that cannot be read is skipped.
    public func entries(since date: Date) -> [Entry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return names().filter { $0.prefix(10) >= day(date) }
            .compactMap { FileManager.default.contents(atPath: "\(folder)/\($0)") }
            .flatMap { $0.split(separator: 10) }
            .compactMap { try? decoder.decode(Entry.self, from: $0) }
            .filter { $0.at >= date }
    }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".jsonl") }.sorted()
    }

    private func prune(before day: String) {
        for name in names() where name.prefix(10) < day { try? FileManager.default.removeItem(atPath: "\(folder)/\(name)") }
    }

    private func day(_ date: Date) -> String { String(date.formatted(.iso8601.year().month().day()).prefix(10)) }
}
