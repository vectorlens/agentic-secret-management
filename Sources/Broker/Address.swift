import Foundation

/// The address of a page, read strictly, since what is approved here must be what the browser opens.
public struct Address: Equatable {
    public let scheme: String
    public let host: String
    /// Nil when it is the usual one for the scheme.
    public let port: Int?
    /// As passed to the browser.
    public let text: String
    private let path: String
    private let rest: String

    public init?(_ text: String) {
        // Browsers and URLComponents disagree about these.
        guard text.utf8.count <= 4000, !text.contains("\\"), !text.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7f }),
            let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
            parts.user == nil, parts.password == nil,
            let host = parts.encodedHost?.lowercased(), !host.isEmpty, host.utf8.count <= 100, !host.contains("%"), let whole = parts.string
        else { return nil }
        (self.scheme, self.host, self.text) = (scheme, host, whole)
        port = parts.port == (scheme == "https" ? 443 : 80) ? nil : parts.port
        path = (parts.path.isEmpty ? "/" : parts.path) + (parts.query == nil ? "" : "?…")
        rest = (parts.path.isEmpty ? "/" : parts.path) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "") + (parts.percentEncodedFragment.map { "#" + $0 } ?? "")
    }

    /// Saved addresses often lack the scheme.
    init?(saved text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        self.init(text.contains("://") ? text : "https://" + text)
    }

    public var hostAndPort: String { port.map { "\(host):\($0)" } ?? host }
    public var origin: String { "\(scheme)://\(hostAndPort)" }

    /// With the path, because a page elsewhere on the same site can use a password for something other than signing in.
    public var shown: String { line(hostAndPort + path, limit: 200) }

    /// Nothing left out, for the person only: the query can hold tokens, but can also decide what a button does.
    /// Nil when it is too long to be looked at.
    var whole: String? {
        let text = hostAndPort + rest
        return text.count <= 300 && text == line(text, limit: 301) ? text : nil
    }

    public var isFillable: Bool { scheme == "https" || (scheme == "http" && (host == "localhost" || host == "127.0.0.1")) }

    public func mayShowForm(of saved: [Website]) -> Bool { saved.contains(where: isSaved) }
    public func mayReceiveForm(of saved: [Website]) -> Bool { saved.contains { isSaved($0) || isUnder($0) } }

    private var bareHost: String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

    /// Only the saved address itself, with or without "www.". Stricter than 1Password, which also fills subdomains:
    /// those can belong to someone else, such as a customer's page on a hosting service.
    private func isSaved(_ website: Website) -> Bool {
        guard website.fill != .never, isFillable, let saved = Address(saved: website.url) else { return false }
        return port == saved.port && bareHost == saved.bareHost
    }

    /// A form may send to a subdomain of the saved address. "www." counts here: next to www.gov.pl live the
    /// sites of other people, so only what is under www.gov.pl itself qualifies.
    private func isUnder(_ website: Website) -> Bool {
        guard website.fill == .site, isFillable, let saved = Address(saved: website.url) else { return false }
        return port == saved.port && saved.host.contains(".") && host.hasSuffix("." + saved.host)
    }
}
