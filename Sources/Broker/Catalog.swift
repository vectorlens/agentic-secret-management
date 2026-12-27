import Foundation
import Shared

/// Names of vaults and items, kept in memory only.
public final class Catalog {
    private struct Shelf {
        var version: Int
        /// Nil when the account may not read the vault.
        var items: [ListedItem]?
        var read = Date()
    }
    private let source: SecretSource
    private let freshness: TimeInterval
    // One at a time: agents starting together then ask once, and 1Password is not faster with more.
    private let lock = NSLock()
    private var vaults: [ListedVault] = []
    private var read = Date.distantPast
    private var shelves: [String: Shelf] = [:]

    public init(source: SecretSource, freshness: TimeInterval = 600) { (self.source, self.freshness) = (source, freshness) }

    /// `unreadable` counts vaults this account sees but may not read.
    public func search(_ words: [String], vault: String?) throws -> (found: [(item: ItemName, category: String)], unreadable: Int) {
        lock.lock()
        defer { lock.unlock() }
        // A minute is short enough that an item just added by the person is found.
        try refresh(olderThan: 60)
        let (readable, unreadable) = try contents(vault)
        let found = readable.flatMap { place in
            place.items.filter { item in
                let text = ([item.title, place.vault.name] + item.websites.compactMap { site(ofAddress: $0.url) } + item.tags).joined(separator: "\n")
                return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }.map { (ItemName(id: $0.id, title: line($0.title, limit: 100), vault: place.vault), $0.category) }
        }
        return (found, unreadable)
    }

    /// Exactly one item. Several with the same name are never guessed between.
    public func find(_ query: ItemQuery) throws -> ItemName {
        lock.lock()
        defer { lock.unlock() }
        try refresh(olderThan: freshness)
        var found = (try? matching(query)) ?? []
        // Something new or renamed may be missing from the copy, but repeated typos must not flood 1Password.
        if found.isEmpty, read.timeIntervalSinceNow < -5 { try refresh(olderThan: 0) }
        if found.isEmpty { found = try matching(query) }
        if found.count == 1 { return found[0] }
        let place = query.vault.map { " in the vault \"\(line($0, limit: 80))\"" } ?? ""
        let name = line(query.item, limit: 80)
        if found.isEmpty { throw SourceError("there is no item \"\(name)\"\(place); find it with: \(Product.command) search <words>") }
        let choices = found.prefix(10).map { "op://\($0.vault.id)/\($0.id) (\($0.title), \($0.vault.name))" }.joined(separator: ", ")
        throw SourceError("\(found.count) items are called \"\(name)\"\(place); use one of: \(choices)")
    }

    /// Items of the kind that signs in to websites, saved for this very address.
    func logins(for page: Address) throws -> [(item: ItemName, websites: [Website])] {
        lock.lock()
        defer { lock.unlock() }
        // Always current: the person may have just added the address the last attempt was missing.
        try refresh(olderThan: 0)
        return try contents(nil).readable.flatMap { place in
            place.items.filter { $0.category == "Login" && page.mayShowForm(of: $0.websites) }
                .map { (ItemName(id: $0.id, title: line($0.title, limit: 100), vault: place.vault), $0.websites) }
        }
    }

    /// Every vault that can be read, the person's own one first.
    func readableVaults() throws -> [VaultName] {
        lock.lock()
        defer { lock.unlock() }
        try refresh(olderThan: freshness)
        let readable = Set(try contents(nil).readable.map(\.vault))
        return (vaults.filter(\.isPersonal) + vaults.filter { !$0.isPersonal }).map(\.vault).filter(readable.contains)
    }

    /// Makes the next search see an item that was just created.
    func forget() {
        lock.lock()
        defer { lock.unlock() }
        read = .distantPast
    }

    private func matching(_ query: ItemQuery) throws -> [ItemName] {
        let all = try contents(query.vault).readable.flatMap { place in
            place.items.filter { matches(query.item, $0.id, $0.title) }
                .map { ItemName(id: $0.id, title: line($0.title, limit: 100), vault: place.vault) }
        }
        return all.filter { $0.id == query.item }.first.map { [$0] } ?? all
    }

    private func places(_ name: String?) throws -> [ListedVault] {
        guard let name else { return vaults }
        let found = vaults.filter { matches(name, $0.vault.id, $0.vault.name) }
        if found.isEmpty { throw SourceError("there is no vault \"\(line(name, limit: 80))\"") }
        return found
    }

    private func refresh(olderThan age: TimeInterval) throws {
        guard -read.timeIntervalSinceNow >= age else { return }
        vaults = try source.vaults().map { ListedVault(vault: VaultName(id: $0.vault.id, name: line($0.vault.name, limit: 80)), version: $0.version, isPersonal: $0.isPersonal) }
        read = Date()
        let known = Set(vaults.map(\.vault.id))
        shelves = shelves.filter { known.contains($0.key) }
    }

    /// A vault without access is left out unless it was named. Any other failure stops the call:
    /// a vault missing for a moment could hide a second item with the same title.
    private func contents(_ name: String?) throws -> (readable: [(vault: VaultName, items: [ListedItem])], unreadable: Int) {
        let places = try places(name)
        try fill(places.filter { place in
            guard let shelf = shelves[place.vault.id], shelf.version == place.version else { return true }
            // Access can be given without the vault changing.
            return shelf.items == nil && (name != nil || -shelf.read.timeIntervalSinceNow > freshness)
        })
        let readable = places.compactMap { place in shelves[place.vault.id]?.items.map { (place.vault, $0) } }
        if readable.isEmpty, let name { throw SourceError("this 1Password account may not read the vault \"\(line(name, limit: 80))\"") }
        return (readable, places.count - readable.count)
    }

    /// Four at once, since the first search across a large account would otherwise take over a minute.
    /// On threads of their own: a shared pool may have none left while its threads wait here.
    private func fill(_ places: [ListedVault]) throws {
        let state = NSLock()
        var waiting = places[...]
        var failure: Error?
        let done = DispatchGroup()
        for _ in 0..<min(4, places.count) {
            done.enter()
            Thread.detachNewThread { [self] in
                defer { done.leave() }
                while let place = state.withLock({ failure == nil ? waiting.popFirst() : nil }) {
                    let result = Result { try source.items(in: place.vault) }
                    state.withLock {
                        switch result {
                        case .success(let items): shelves[place.vault.id] = Shelf(version: place.version, items: items)
                        case .failure(let error as SourceError) where error.isDenied: shelves[place.vault.id] = Shelf(version: place.version, items: nil)
                        case .failure(let error): failure = error
                        }
                    }
                }
            }
        }
        done.wait()
        if let failure { throw failure }
    }
}

private func matches(_ wanted: String, _ id: String, _ name: String) -> Bool {
    wanted == id || wanted.compare(name, options: .caseInsensitive) == .orderedSame
}
