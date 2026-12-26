import Foundation

public struct VaultName: Hashable, Codable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { (self.id, self.name) = (id, name) }
}

public struct ItemName: Hashable, Codable {
    public var id: String
    public var title: String
    public var vault: VaultName
    public init(id: String, title: String, vault: VaultName) { (self.id, self.title, self.vault) = (id, title, vault) }
}

public struct Website: Codable, Equatable {
    public enum Fill: String, Codable { case site, host, never }
    public var url: String
    public var fill: Fill
}

/// Where secrets are kept. 1Password is the first one.
public protocol SecretSource {
    /// The version changes whenever an item in the vault does.
    func vaults() throws -> [(vault: VaultName, version: Int)]
    func items(in vault: VaultName) throws -> [ListedItem]
    func describe(_ item: ItemName) throws -> DescribedItem
    /// In the order asked. The only call that returns secrets.
    func resolve(_ secrets: [(item: ItemName, field: String)]) throws -> [String]
}

public struct ListedItem: Codable {
    public var id: String
    public var title: String
    public var category: String
    public var websites: [Website]
    public var tags: [String]
}

public struct DescribedItem: Codable {
    public struct Field: Codable {
        public var id: String
        public var label: String
        public var section: String?
        public var type: String
    }
    public var category: String
    public var websites: [Website]
    public var fields: [Field]
    public var files: [String]
}

/// Said to the agent as it is, so it never holds a secret.
public struct SourceError: Error, Equatable {
    public var message: String
    /// The account sees the vault but may not read it.
    public var isDenied: Bool
    public init(_ message: String, isDenied: Bool = false) { (self.message, self.isDenied) = (message, isDenied) }
}
