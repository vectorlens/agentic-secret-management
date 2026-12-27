import AppKit
import Broker
import ServiceManagement
import Shared

enum OpenAtLogin {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws {
        guard on != isOn else { return }
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

/// The key in the menu bar: recent uses, consents and settings.
final class MenuBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let journal: Journal
    private let gate: Gate
    private let openSetup: () -> Void
    /// Something that keeps the app from working, shown on top.
    var problem: String? { didSet { item.button?.contentTintColor = problem == nil ? nil : .systemRed } }

    init(journal: Journal, gate: Gate, openSetup: @escaping () -> Void) {
        (self.journal, self.gate, self.openSetup) = (journal, gate, openSetup)
        super.init()
        let image = Bundle.main.url(forResource: "menu", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
        // Drawn in the menu bar's own colour.
        image?.isTemplate = true
        image?.accessibilityDescription = Product.name
        item.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let problem {
            menu.addItem(label("⚠️ " + problem))
            menu.addItem(.separator())
        }
        menu.addItem(label(t("Recent uses")))
        let recent = journal.entries(since: Date().addingTimeInterval(-2 * 86400)).filter { !$0.items.isEmpty }
        if recent.isEmpty { menu.addItem(label(t("None yet"))) }
        for entry in recent.suffix(15).reversed() {
            let items = entry.items.prefix(3).joined(separator: ", ") + (entry.items.count > 3 ? "…" : "")
            let title = "\(entry.at.formatted(date: .omitted, time: .shortened))  \(entry.caller.title): \(items)\(suffix(entry))"
            let row = action(line(title, limit: 110), #selector(openSession(_:)))
            row.representedObject = entry.caller.link
            row.isEnabled = entry.caller.link != nil
            row.toolTip = entry.caller.step
            menu.addItem(row)
        }
        menu.addItem(.separator())
        let sessions = gate.openSessions
        if sessions > 0 { menu.addItem(action(t("Take back all access (sessions: %d)", sessions), #selector(revoke))) }
        menu.addItem(action(t("Open the Journal"), #selector(openJournal)))
        menu.addItem(action(t("Setup…"), #selector(setup)))
        if let checkers = Integration.checkers(of: Set(Settings.load().agents ?? [])) {
            let check = action(t("Check Requests with %@", checkers), #selector(toggleCheck))
            check.state = Settings.load().checksRequests == true ? .on : .off
            check.toolTip = t("A request that does not fit the task gets a yellow triangle. The model of the agent that asks gets the request’s details and your last message, never a secret.")
            menu.addItem(check)
        }
        let login = action(t("Open at Login"), #selector(toggleLogin))
        login.state = OpenAtLogin.isOn ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(action(t("Quit %@", Product.name), #selector(quit)))
    }

    private func suffix(_ entry: Entry) -> String {
        switch entry.outcome {
        case .passed: entry.action == .show ? " (" + t("looked, no values") + ")" : ""
        case .approved: " (" + t("you allowed it") + ")"
        case .denied: " (" + t("you said no") + ")"
        case .unanswered: " (" + t("no answer") + ")"
        case .stopped: " (" + t("stopped") + ")"
        case .failed: " (" + t("failed") + ")"
        }
    }

    private func label(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: line(title, limit: 110), action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func openSession(_ item: NSMenuItem) {
        if let link = (item.representedObject as? String).flatMap(URL.init), link.scheme == "claude" { NSWorkspace.shared.open(link) }
    }
    @objc private func revoke() { gate.revokeAll() }
    @objc private func openJournal() { NSWorkspace.shared.open(URL(fileURLWithPath: Folder.standard.journal)) }
    @objc private func setup() { openSetup() }
    @objc private func toggleCheck() {
        do { try Settings.change { $0.checksRequests = $0.checksRequests != true } } catch { NSAlert(error: error).runModal() }
    }
    @objc private func toggleLogin() {
        do { try OpenAtLogin.set(!OpenAtLogin.isOn) } catch { NSAlert(error: error).runModal() }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
