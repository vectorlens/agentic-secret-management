import AppKit
import Broker
import Shared
import os

signal(SIGPIPE, SIG_IGN)
let log = Logger(subsystem: Product.identifier, category: "app")
let folder = Folder.standard

func stop(_ message: String) -> Never {
    log.error("cannot start: \(message, privacy: .public)")
    let alert = NSAlert()
    alert.messageText = t("%@ cannot start", Product.name)
    alert.informativeText = message
    alert.runModal()
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// Only for checking how the window looks: draws it into files and shows nothing.
if let index = CommandLine.arguments.firstIndex(of: "--draw-windows"), index + 1 < CommandLine.arguments.count {
    drawWindows(into: CommandLine.arguments[index + 1])
    exit(0)
}

do {
    try FileManager.default.createDirectory(atPath: folder.path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
} catch { stop(error.localizedDescription) }

// Two copies would take the socket from each other and keep separate consents. Held until the process ends.
let only = open(folder.path + "/lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
if flock(only, LOCK_EX | LOCK_NB) != 0 { exit(0) }

final class Delegate: NSObject, NSApplicationDelegate {
    private let journal: Journal
    private let gate = Gate(
        approver: ApprovalWindow(),
        reviewer: ModelReviewer(
            isOn: { Settings.load().checksRequests == true }, models: Dictionary(uniqueKeysWithValues: Integration.all.compactMap { each in each.checker.map { (each.agent, $0) } }), folder: folder.path,
            language: Bundle.main.preferredLocalizations.first ?? "en"))
    private let admission = Admission(Settings.load().agents ?? [])
    private var menu: MenuBar!
    private var core: Core?
    private var setup: SetupWindow?

    override init() {
        do { journal = try Journal(folder: folder.journal) } catch { stop(error.localizedDescription) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = editMenu()
        menu = MenuBar(journal: journal, gate: gate, openSetup: { [weak self] in self?.openSetup() })
        let settings = Settings.load()
        if let account = settings.account { start(Core.source(account)) } else { menu.problem = t("Not set up yet") }
        if settings.usesBrowser == true { do { try BrowserFiles.install() } catch { log.error("cannot update the extension: \(error)") } }
        if settings.account == nil || settings.isSetUp == nil || (settings.agents ?? []).isEmpty { openSetup() }
    }

    /// Opening the app again while it runs, which people do when they see no window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSetup()
        return false
    }

    private func start(_ source: OnePassword) {
        core = Core(source: source, gate: gate, journal: journal, admission: admission) { [weak self] in
            self?.menu.problem = t("Commands cannot reach the app. Quit it and open it again.")
        }
        menu.problem = nil
    }

    private func openSetup() {
        if let setup { return setup.show() }
        let access = Setup.Access(admits: admission.admits, admit: admission.admit) { [weak self, admission] agent in
            if let core = self?.core { core.disconnect(agent) } else { admission.remove(agent) }
        }
        let steps = Setup(journal: journal, access: access, isChromeConnected: { [weak self] in self?.core?.sites.isConnected ?? false }, chromeRefusal: { [weak self] in self?.core?.sites.problem }) { [weak self] in self?.use($0, $1) }
        if core != nil { steps.accountWorks() }
        let window = SetupWindow(steps) { [weak self] in self?.setup = nil }
        setup = window
        window.show()
    }

    /// Everything is built around one account, so a change starts the app again.
    private func use(_ account: String, _ source: OnePassword) {
        let isChange = core != nil
        if isChange, account == Settings.load().account { return }
        do { try Settings.change { $0.account = account } } catch { stop(error.localizedDescription) }
        guard isChange else { return start(source) }
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/bin/sh")
        opener.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh", "\(getpid())", Bundle.main.bundlePath]
        try? opener.run()
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let core else { return .terminateNow }
        DispatchQueue.global().async {
            core.drain()
            // Not through the main queue: when quitting began in a block of that queue, it runs nothing until we have quit.
            RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { sender.reply(toApplicationShouldTerminate: true) }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }
}

/// Without it, copy and paste do not work in the setup window's text field.
private func editMenu() -> NSMenu {
    let app = NSMenu()
    app.addItem(withTitle: t("Quit %@", Product.name), action: #selector(NSApplication.terminate), keyEquivalent: "q")
    let edit = NSMenu(title: t("Edit"))
    edit.addItem(withTitle: t("Cut"), action: #selector(NSText.cut), keyEquivalent: "x")
    edit.addItem(withTitle: t("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: t("Paste"), action: #selector(NSText.paste), keyEquivalent: "v")
    edit.addItem(withTitle: t("Select All"), action: #selector(NSText.selectAll), keyEquivalent: "a")
    edit.addItem(withTitle: t("Close"), action: #selector(NSWindow.performClose), keyEquivalent: "w")
    let menu = NSMenu()
    for submenu in [app, edit] {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }
    return menu
}

let terminated = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
signal(SIGTERM, SIG_IGN)
terminated.setEventHandler { NSApp.terminate(nil) }
terminated.resume()

let delegate = Delegate()
app.delegate = delegate
app.run()
