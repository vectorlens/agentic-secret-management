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

public struct ListedVault {
    public var vault: VaultName
    /// Changes whenever an item in the vault does.
    public var version: Int
    /// Belongs to this person alone.
    public var isPersonal: Bool
    public init(vault: VaultName, version: Int, isPersonal: Bool = false) { (self.vault, self.version, self.isPersonal) = (vault, version, isPersonal) }
}

/// Where secrets are kept. 1Password is the first one.
public protocol SecretSource {
    func vaults() throws -> [ListedVault]
    func items(in vault: VaultName) throws -> [ListedItem]
    func describe(_ item: ItemName) throws -> DescribedItem
    /// In the order asked. The only call that returns secrets.
    func resolve(_ secrets: [(item: ItemName, field: String)]) throws -> [String]
}

public enum SignInValue: String { case username, password, otp }

public struct LoginDetails: Decodable, Equatable {
    public var username: String
    /// The item has a two-factor code that a site has accepted.
    public var hasCode: Bool
    /// Made for a sign-up nobody has seen through to the end.
    public var unconfirmed: Bool
    public init(username: String, hasCode: Bool = false, unconfirmed: Bool = false) {
        (self.username, self.hasCode, self.unconfirmed) = (username, hasCode, unconfirmed)
    }
}

/// What signing in to websites and changing items needs besides reading.
public protocol LoginSource: SecretSource {
    func login(_ item: ItemName) throws -> LoginDetails
    func value(_ kind: SignInValue, of item: ItemName) throws -> String?
    /// Makes the password and saves it before any page sees it.
    func createLogin(in vault: VaultName, title: String, username: String, website: String) throws -> ItemName
    func confirmLogin(_ item: ItemName) throws
    /// Throws when the field cannot take a secret. Writes nothing.
    func wouldOverwrite(_ field: String, in item: ItemName) throws -> Bool
    /// Returns the reference of what was saved and read back.
    func store(_ value: String, as field: String, in item: ItemName, overwriting: Bool) throws -> String
    /// Returns the ID of the new field, marked as unconfirmed.
    func addCode(_ address: String, to item: ItemName) throws -> String
    func code(_ field: String, of item: ItemName) throws -> String?
    func confirmCode(_ field: String, of item: ItemName) throws
    /// Throws when the change cannot be made. Writes nothing.
    func preview(_ edit: ItemEdit, of item: ItemName) throws -> ItemEdit
    func apply(_ edit: ItemEdit, to item: ItemName) throws
}

/// A change of an item with what is there now, which has to be the same when it is made.
public struct ItemEdit: Codable, Equatable {
    public struct Field: Codable, Equatable {
        public var label: String
        public var value: String
        /// Nil for a field that is not there yet.
        public var was: String?
        public init(label: String, value: String, was: String? = nil) { (self.label, self.value, self.was) = (label, value, was) }
    }
    /// Nil for what stays as it is.
    public var title: String?
    public var website: String?
    public var fields: [Field]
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
    /// Sites named in fields, since only some kinds of items have websites. Enough to save a key there, not to sign in.
    public var addresses: [Website] = []
    public var fields: [Field]
    public var files: [String]
}

/// Said to the agent as it is, so it never holds a secret.
public struct SourceError: Error, Equatable {
    public var message: String
    /// The account sees the vault but may not read it.
    public var isDenied: Bool
    /// It failed while something was being saved, which may have gone through.
    public var isUnsure: Bool
    public init(_ message: String, isDenied: Bool = false, isUnsure: Bool = false) {
        (self.message, self.isDenied, self.isUnsure) = (message, isDenied, isUnsure)
    }
}
