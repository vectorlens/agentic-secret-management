import Foundation

public enum Request: Codable {
    /// Items whose title, vault, website or tag contains every word.
    case search(words: [String], vault: String?)
    case show(ItemQuery)
    /// The reason is the agent's own words, shown to the person as such.
    case access([ItemQuery], reason: String?)
    case read(Reference)
    case run(program: String, [Variable])
}

public enum Reply: Codable {
    /// `unreadable` counts vaults this account sees but may not read.
    case found([Found], more: Int, unreadable: Int)
    case outline(Outline)
    case granted(String, [Outline])
    case values([String])
    case refused(String)
}

public struct Found: Codable, Equatable {
    public var title: String
    public var vault: String
    public var category: String
    public var reference: String
    public init(title: String, vault: String, category: String, reference: String) {
        (self.title, self.vault, self.category, self.reference) = (title, vault, category, reference)
    }
}

/// An item without its values.
public struct Outline: Codable, Equatable {
    public struct Field: Codable, Equatable {
        public var label: String
        public var type: String
        public var reference: String
        public init(label: String, type: String, reference: String) { (self.label, self.type, self.reference) = (label, type, reference) }
    }
    public var title: String
    public var vault: String
    public var category: String
    public var websites: [String]
    public var fields: [Field]
    public var files: [String]
    public init(title: String, vault: String, category: String, websites: [String], fields: [Field], files: [String]) {
        (self.title, self.vault, self.category) = (title, vault, category)
        (self.websites, self.fields, self.files) = (websites, fields, files)
    }
}
