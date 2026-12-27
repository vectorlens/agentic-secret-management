import AppKit
import Broker
import LocalAuthentication
import Shared
import SwiftUI

/// Where the person is with setting up. Every step looks at what is really there instead of remembering a click.
final class Setup: ObservableObject {
    enum Step: Int, CaseIterable { case onePassword, agents, chrome, tryIt }

    @Published var account: String
    @Published private(set) var vaults: Int?
    @Published private(set) var isConnecting = false
    @Published private(set) var accountProblem: String?

    /// The agents that are let in, by name.
    @Published private(set) var connected: Set<String> = []
    /// Those of them whose own settings no longer have our tools.
    @Published private(set) var withoutTools: Set<String> = []
    @Published private(set) var agentInProgress: String?
    @Published private(set) var agentProblem: (agent: String, text: String)?

    @Published private(set) var hasChrome = false
    @Published private(set) var isChromeSkipped = false
    @Published private(set) var isChromeOpened = false
    @Published private(set) var chromeProblem: String?

    @Published private(set) var wasUsed = false
    @Published var opensAtLogin = true
    @Published var checksRequests = Settings.load().checksRequests == true {
        didSet { do { try Settings.change { $0.checksRequests = checksRequests } } catch { log.error("cannot save the setting: \(error)") } }
    }
    /// While the person follows the steps in another app.
    @Published private(set) var staysInFront = false
    /// Opened by a click on its title, instead of the next one to do.
    @Published var opened: Step?

    /// Which agents the app answers.
    struct Access {
        var admits: (String) -> Bool
        var admit: (String) -> Void
        var disconnect: (String) -> Void
    }

    private let connect: (String, OnePassword) -> Void
    private let access: Access
    private let journal: Journal
    private let isChromeConnected: () -> Bool
    /// Why Chrome was not let in.
    private let chromeRefusal: () -> String?
    private let started = Date()
    private var timer: Timer?

    /// `connect` gets a source that has just been let into the account.
    init(journal: Journal, access: Access, isChromeConnected: @escaping () -> Bool, chromeRefusal: @escaping () -> String?, connect: @escaping (String, OnePassword) -> Void) {
        (self.journal, self.access, self.isChromeConnected, self.chromeRefusal, self.connect) = (journal, access, isChromeConnected, chromeRefusal, connect)
        account = Settings.load().account ?? ""
        isChromeSkipped = Settings.load().isSetUp == true && Settings.load().usesBrowser != true
        if Settings.load().isSetUp == true { opensAtLogin = OpenAtLogin.isOn }
    }

    /// For samples of the window.
    init(sample: Step, isOpened: Bool = false, connected agents: Set<String> = []) {
        (journal, isChromeConnected, chromeRefusal, connect) = (try! Journal(folder: NSTemporaryDirectory() + "agentic-secret-management-sample"), { false }, { nil }, { _, _ in })
        access = Access(admits: { _ in false }, admit: { _ in }, disconnect: { _ in })
        account = "Acme"
        if sample.rawValue > 0 { vaults = 12 }
        if sample.rawValue > 1 { connected = ["Claude"] }
        if !agents.isEmpty { (connected, opened) = (agents, .agents) }
        hasChrome = sample.rawValue > 2
        isChromeOpened = isOpened
    }

    var hasAccount: Bool { vaults != nil }
    /// 1Password also takes an account's ID, which says nothing to a person.
    var accountName: String { account.wholeMatch(of: /[A-Z0-9]{26}/) == nil ? account : t("connected") }

    func isDone(_ step: Step) -> Bool {
        switch step {
        case .onePassword: hasAccount
        case .agents: !connected.subtracting(withoutTools).isEmpty
        case .chrome: hasChrome
        case .tryIt: wasUsed
        }
    }

    var current: Step { Step.allCases.first { !isDone($0) && !($0 == .chrome && isChromeSkipped) } ?? .tryIt }
    var open: Step { opened ?? current }

    func watch() {
        look()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.look() }
    }

    func stopWatching() { timer?.invalidate() }

    private func look() {
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<Setup, T>, _ value: T) { if self[keyPath: path] != value { self[keyPath: path] = value } }
        let before = current
        let admitted = Integration.all.filter { access.admits($0.agent) }
        set(\.connected, Set(admitted.map(\.agent)))
        set(\.withoutTools, Set(admitted.filter { !$0.hasTools }.map(\.agent)))
        set(\.hasChrome, isChromeConnected())
        if isChromeOpened { set(\.chromeProblem, chromeRefusal()) }
        set(\.wasUsed, journal.entries(since: started).contains { $0.outcome != .stopped })
        if current != before { (opened, staysInFront) = (nil, false) }
    }

    /// Shows that the account chosen earlier still works, without asking 1Password anything.
    func accountWorks() { vaults = vaults ?? 0 }

    func connectAccount() {
        let name = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isConnecting else { return }
        // 1Password's own question must not end up under this window.
        (isConnecting, accountProblem, staysInFront) = (true, nil, false)
        let source = Core.source(name)
        DispatchQueue.global().async { [self] in
            let result = Result { try source.vaults().count }
            DispatchQueue.main.async { [self] in
                isConnecting = false
                switch result {
                case .success(let count):
                    (vaults, opened) = (count, nil)
                    connect(name, source)
                case .failure(let error): accountProblem = Self.explain((error as? SourceError)?.message ?? error.localizedDescription)
                }
                NSApp.activate()
            }
        }
    }

    /// 1Password answers in terms of its SDK.
    private static func explain(_ message: String) -> String {
        if message.contains("Account not found") { return t("1Password has no account with this name. Copy it exactly from the top of the sidebar.") }
        if message.contains("in time") || message.contains("denied") || message.contains("cancel") { return t("1Password did not get your approval. Try again and approve its question.") }
        return t("1Password did not answer. Check that it is open and that the setting above is on.") + " (" + line(message, limit: 140) + ")"
    }

    /// Asks for a finger, so that no program can let an agent in by pressing the button.
    func connect(_ integration: Integration) {
        guard agentInProgress == nil else { return }
        (agentInProgress, agentProblem) = (integration.agent, nil)
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: t("let %@ ask for your passwords and keys", integration.title)) { [self] confirmed, _ in
            guard confirmed else { return DispatchQueue.main.async { [self] in agentInProgress = nil } }
            change(integration) {
                try integration.addTools()
                try Settings.change { $0.agents = Array(Set($0.agents ?? []).union([integration.agent])).sorted() }
                self.access.admit(integration.agent)
            }
        }
    }

    /// Turned away first, whatever happens to the agent's own settings.
    func disconnect(_ integration: Integration) {
        guard agentInProgress == nil else { return }
        (agentInProgress, agentProblem) = (integration.agent, nil)
        access.disconnect(integration.agent)
        change(integration) {
            try Settings.change { $0.agents?.removeAll { $0 == integration.agent } }
            try integration.removeTools()
        }
    }

    private func change(_ integration: Integration, _ work: @escaping () throws -> Void) {
        DispatchQueue.global().async { [self] in
            let result = Result(catching: work)
            DispatchQueue.main.async { [self] in
                agentInProgress = nil
                if case .failure(let error) = result { agentProblem = (integration.agent, (error as? Integration.Problem)?.message ?? error.localizedDescription) }
                look()
            }
        }
    }

    /// Prepares the files and opens the page where the extension is added.
    func openChrome() {
        chromeProblem = nil
        do {
            try BrowserFiles.install()
            try Settings.change { $0.usesBrowser = true }
        } catch { return chromeProblem = error.localizedDescription }
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Browser.chrome.bundle) else {
            return chromeProblem = t("Google Chrome is not on this Mac.")
        }
        NSWorkspace.shared.open([URL(string: "chrome://extensions/")!], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        (isChromeOpened, staysInFront) = (true, true)
    }

    func openOnePassword() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.1password.1password") else {
            NSWorkspace.shared.open(URL(string: "https://1password.com/downloads/mac/")!)
            return
        }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        staysInFront = true
    }

    func showExtension() { NSWorkspace.shared.activateFileViewerSelecting([BrowserFiles.extensionFolder]) }

    func skipChrome() { (isChromeSkipped, opened, staysInFront) = (true, nil, false) }

    func finish() {
        try? Settings.change { $0.isSetUp = true }
        do { try OpenAtLogin.set(opensAtLogin) } catch { log.error("cannot open at login: \(error)") }
    }
}
