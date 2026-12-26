import AppKit
import Broker
import Shared
import os

/// Everything that works once an account is chosen.
final class Core {
    static let extensionID = "kohdoknkhjnheadjchhdjgkkfdemgaac"
    static let helpers = Bundle.main.bundleURL.appending(path: "Contents/Helpers").path
    static let command = "\(helpers)/\(Product.command)"
    static let relay = "\(helpers)/\(Product.command)-browser"

    let sites: Sites
    private let server: Server
    private let port: BrowserPort?

    static func source(_ account: String) -> OnePassword { OnePassword(helper: command + "-1password", account: account) }

    /// `failed` is called on the main thread when a socket stops working.
    init(source: OnePassword, gate: Gate, journal: Journal, admission: Admission, failed: @escaping () -> Void) {
        guard let client = codeHash(ofFile: Self.command), let relay = codeHash(ofFile: Self.relay) else { stop(t("The app is damaged. Install it again.")) }
        let memory = Sites.VaultMemory(load: { Settings.load().vaultForNewLogins }, save: { vault in try? Settings.change { $0.vaultForNewLogins = vault } })
        sites = Sites(source: source, gate: gate, journal: journal, vaultMemory: memory, wakeBrowser: openBrowser)
        server = Server(source: source, gate: gate, journal: journal, sites: sites, recogniser: Recogniser(), admission: admission, client: client, socket: folder.socket)
        port = BrowserPort(
            sites: sites, socket: folder.browserSocket, extensionVersion: BrowserFiles.bundledVersion,
            mayEnter: Browser.chrome.doorman(relay: relay, extensionID: Self.extensionID))
        for listen in [server.listen, port!.listen] {
            Thread.detachNewThread {
                do { try listen() } catch {
                    log.error("socket failed: \(error)")
                    DispatchQueue.main.async(execute: failed)
                }
            }
        }
    }

    func disconnect(_ agent: String) { server.disconnect(agent) }
    func drain() { server.drain(for: 5) }
}

/// Without bringing it to the front. Does nothing when it runs or was never connected.
private func openBrowser() {
    guard Settings.load().usesBrowser == true, NSRunningApplication.runningApplications(withBundleIdentifier: Browser.chrome.bundle).isEmpty,
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Browser.chrome.bundle)
    else { return }
    let quietly = NSWorkspace.OpenConfiguration()
    (quietly.activates, quietly.hides) = (false, true)
    NSWorkspace.shared.openApplication(at: path, configuration: quietly)
}

/// What Chrome needs on disk: the extension's files and the note that lets it start the relay.
enum BrowserFiles {
    private static let bundled = Bundle.main.resourcePath.map { $0 + "/Extension" } ?? ""
    static let extensionFolder = URL(fileURLWithPath: folder.browserExtension)
    static let bundledVersion = version(in: bundled)

    static func install() throws {
        try Browser.chrome.register(relay: Core.relay, extensionID: Core.extensionID)
        guard version(in: folder.browserExtension) != bundledVersion else { return }
        // Replaced whole, so that files of an older version do not stay behind.
        let new = folder.path + "/Extension.new"
        try? FileManager.default.removeItem(atPath: new)
        try FileManager.default.copyItem(atPath: bundled, toPath: new)
        try? FileManager.default.removeItem(at: extensionFolder)
        try FileManager.default.moveItem(atPath: new, toPath: folder.browserExtension)
    }

    /// Whether other programs may run scripts in Chrome's pages, the window with the password among them.
    static var letsScriptsIn: Bool {
        let chrome = NSHomeDirectory() + "/Library/Application Support/Google/Chrome"
        let profiles = (try? FileManager.default.contentsOfDirectory(atPath: chrome)) ?? []
        return profiles.contains { profile in
            let read = FileManager.default.contents(atPath: "\(chrome)/\(profile)/Preferences").flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            return (read?["browser"] as? [String: Any])?["allow_javascript_apple_events"] as? Bool == true
        }
    }

    private static func version(in folder: String) -> String? {
        let manifest = FileManager.default.contents(atPath: folder + "/manifest.json").flatMap { try? JSONDecoder().decode(JSON.self, from: $0) }
        return manifest?["version"]?.string
    }
}
