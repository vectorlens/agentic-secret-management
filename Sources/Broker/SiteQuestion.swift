/// What the person is asked before something happens on a website, or to an item itself.
public struct SiteQuestion {
    public enum Kind: Equatable {
        case login, confirmIdentity, createAccount, saveSecret, enableTwoFactor, saveRecoveryCodes
        /// The page showed several things that could be the key.
        case pickKey
        /// Without a page.
        case changeItem
    }
    public enum Detail: Equatable {
        case username(String)
        case email(String)
        case personal([String])
        /// The password of an earlier sign-up that was not finished.
        case earlierPassword
        case clicks([String])
        case newField(String)
        case overwrites(String)
        /// Saved if the page shows it, in place of what is there.
        case alsoSaves(String)
        /// Typed once if the site asks again who is there.
        case passwordIfAsked
        /// The code or the password, whichever the site asks for.
        case types
        case item(String)
        /// The item has no address of this site. Fine for a new key, which comes from the site and is not given to it.
        case siteNotInItem
        /// The page belongs to an account by this name, which may not be the chosen one.
        case otherAccount(String)
        case edit(ItemEdit.Field)
        case newTitle(String)
        /// From then on the password can be typed there.
        case newWebsite(String)
    }
    public struct Choice: Equatable {
        public var id: String
        public var label: String
        public var vault: String
        public init(id: String, label: String, vault: String) { (self.id, self.label, self.vault) = (id, label, vault) }
    }
    public var kind: Kind
    public var caller: Caller
    /// Empty without a page.
    public var address: String
    public var reason: String?
    public var details: [Detail] = []
    /// Accounts, vaults or keys to pick from. Never empty.
    public var choices: [Choice]
    /// Chosen in advance. Nil when picking the wrong one would matter.
    public var suggested: String?
    public var review: Review?

    public init(kind: Kind, caller: Caller, address: String, reason: String?, details: [Detail] = [], choices: [Choice], suggested: String?) {
        (self.kind, self.caller, self.address, self.reason) = (kind, caller, address, reason)
        (self.details, self.choices, self.suggested) = (details, choices, suggested)
    }
}

public enum SiteAnswer: Equatable { case chosen(String), denied, none }
