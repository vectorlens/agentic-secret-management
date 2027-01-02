import Foundation

public enum Request: Codable {
    /// Items whose title, vault, website or tag contains every word.
    case search(words: [String], vault: String?)
    case show(ItemQuery)
    /// The reason is the agent's own words, shown to the person as such.
    case access([ItemQuery], reason: String?)
    case read(Reference)
    case run(program: String, [Variable])
    case change(ItemQuery, ItemChange, reason: String?)
    case site(SiteRequest)
}

/// What an agent may change in an item without knowing any of its secrets.
public struct ItemChange: Codable {
    public struct Field: Codable {
        public var label: String
        public var value: String
        public init(label: String, value: String) { (self.label, self.value) = (label, value) }
    }
    public var title: String?
    /// Added to the websites that are there.
    public var website: String?
    public var fields: [Field]
    public init(title: String?, website: String?, fields: [Field]) { (self.title, self.website, self.fields) = (title, website, fields) }
}

/// What the browser extension does for an agent. Each is a task of its own that the person approves once.
public enum SiteRequest: Codable {
    case login(SitePage, account: String?)
    /// The site asks an account that is already signed in who is there.
    case confirmIdentity(SitePage, account: String?)
    case createAccount(SitePage, title: String, SignupProfile)
    case saveSecret(SitePage, clicks: [String], prefix: String?, item: ItemQuery, field: String)
    case enableTwoFactor(SitePage, account: String?, clicks: [String], finishClicks: [String])
    case saveRecoveryCodes(SitePage, account: String?, clicks: [String])
    /// The agent has seen that the account works.
    case confirmAccount(task: String)
    case wait(task: String)
}

public struct SitePage: Codable {
    public var url: String
    /// The agent's own words, shown to the person as such.
    public var reason: String
    public init(url: String, reason: String) { (self.url, self.reason) = (url, reason) }
}

public struct SignupProfile: Codable {
    public var username: String
    public var email: String?
    public var firstName: String?
    public var lastName: String?
    public var company: String?
    public var phone: String?
    public init(username: String, email: String?, firstName: String?, lastName: String?, company: String?, phone: String?) {
        (self.username, self.email, self.firstName) = (username, email, firstName)
        (self.lastName, self.company, self.phone) = (lastName, company, phone)
    }
}

public enum Reply: Codable {
    /// `unreadable` counts vaults this account sees but may not read.
    case found([Found], more: Int, unreadable: Int)
    case outline(Outline)
    case granted(String, [Outline])
    case values([String])
    case changed(Outline)
    /// Where a task stands. The object has a `status` and never a secret.
    case task(id: String, JSON)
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
