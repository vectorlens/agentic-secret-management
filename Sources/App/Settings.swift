import Foundation
import Shared

struct Settings: Codable {
    /// The 1Password account's name or ID.
    var account: String?
    /// The agents the person connected, by name. Changed only after a fingerprint or the Mac's password.
    var agents: [String]?
    /// The person connected the browser, so its files are kept up to date.
    var usesBrowser: Bool?
    /// The setup window has been seen through, so it no longer opens by itself.
    var isSetUp: Bool?
    /// A small model looks at each request before the person does.
    var checksRequests: Bool?
    /// Where the last new website account was saved, by ID.
    var vaultForNewLogins: String?

    static func load() -> Settings {
        FileManager.default.contents(atPath: Folder.standard.settings).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    private static let changing = NSLock()

    /// One at a time: a change made from an older copy could let a disconnected agent in again.
    static func change(_ edit: (inout Settings) -> Void) throws {
        changing.lock()
        defer { changing.unlock() }
        var settings = load()
        edit(&settings)
        try settings.save()
    }

    private func save() throws { try JSONEncoder().encode(self).write(to: URL(fileURLWithPath: Folder.standard.settings), options: .atomic) }
}
