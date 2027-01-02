import AppKit
import Broker
import SwiftUI

/// Sample approval windows as pictures, to check the layout in each language without clicking.
func drawWindows(into folder: String) {
    guard let process = ProcessName(getpid()) else { return }
    let caller = Caller(
        agent: "Claude", process: process, title: "Fix the checkout page", project: "shop-website",
        task: "the pay button does nothing on phones, find out why and fix it", step: "Run the payment tests against the sandbox")
    let vault = VaultName(id: "v1", name: "Development")
    let stripe = ItemName(id: "i1", title: "Stripe sandbox key", vault: vault)
    let registry = ItemName(id: "i2", title: "Package registry token", vault: VaultName(id: "v2", name: "Infrastructure"))
    var bare = caller
    (bare.project, bare.task, bare.step) = (nil, nil, nil)
    for (name, question) in [
        ("one", Question(caller: caller, action: .run, items: [stripe], program: "pytest")),
        ("several", Question(caller: caller, action: .access, items: [stripe, registry])),
        ("commas", Question(caller: caller, action: .access, items: [
            ItemName(id: "i1", title: "Web statistics · reporting, read only", vault: vault), ItemName(id: "i2", title: "Search console · service account for the reporting job", vault: vault),
        ])),
        ("most", Question(caller: caller, action: .access, items: (1...Question.mostItems).map { ItemName(id: "m\($0)", title: "Service number \($0) with a longer name", vault: VaultName(id: "v\($0)", name: "Vault \($0)")) })),
        ("antigravity", { var other = caller; (other.agent, other.title, other.task) = ("Antigravity", "Antigravity (412)", nil); var asked = Question(caller: other, action: .run, items: [stripe], program: "pytest"); asked.review = .unavailable; return asked }()),
        ("bare", Question(caller: bare, action: .read, items: [stripe])),
        ("doubt", { var doubted = Question(caller: caller, action: .run, items: [registry], program: "sh"); doubted.review = .doubt("Fixing a button does not need the package registry token."); return doubted }()),
        ("unchecked", { var unchecked = Question(caller: caller, action: .run, items: [stripe], program: "pytest"); unchecked.review = .unavailable; return unchecked }()),
    ] {
        draw(ApprovalWindow.window(for: question).0, name)
    }
    func site(_ kind: SiteQuestion.Kind, _ details: [SiteQuestion.Detail], _ choices: [(String, String)], suggested: Int?) -> SiteQuestion {
        let choices = choices.enumerated().map { SiteQuestion.Choice(id: "\($0)", label: $1.0, vault: $1.1) }
        return SiteQuestion(
            kind: kind, caller: caller, address: "shop.example.com/login", reason: "Check the last orders in the shop's panel", details: details, choices: choices, suggested: suggested.map(String.init))
    }
    for (name, question) in [
        ("login", site(.login, [], [("Shop panel (anna@example.com)", "Work")], suggested: 0)),
        ("confirm", site(.confirmIdentity, [.types], [("Shop panel (anna@example.com)", "Work")], suggested: 0)),
        ("accounts", site(.login, [], [("Shop panel (anna@example.com)", "Work"), ("Shop panel (office@example.com)", "Work")], suggested: nil)),
        ("signup", site(.createAccount, [.username("anna@example.com"), .personal(["Anna", "Example Ltd"])], [("Shop panel", "Work"), ("Shop panel", "Personal")], suggested: 1)),
        ("key", site(.saveSecret, [.clicks(["Create token", "Confirm"]), .overwrites("token")], [("Shop panel", "Work")], suggested: 0)),
        ("key-elsewhere", site(.saveSecret, [.clicks(["Create token"]), .newField("token"), .siteNotInItem], [("Shop panel", "Work")], suggested: 0)),
        ("two-factor", site(.enableTwoFactor, [.clicks(["Enable", "Continue", "Download"]), .alsoSaves("recovery codes"), .passwordIfAsked], [("Shop panel (anna@example.com)", "Work")], suggested: 0)),
        ("change", {
            var asked = site(.changeItem, [.edit(.init(label: "username", value: "office@example.com", was: "anna")), .edit(.init(label: "Plan", value: "Team")), .newWebsite("login.example.com")], [("Shop panel", "Work")], suggested: 0)
            (asked.address, asked.reason) = ("", "The saved username is out of date")
            return asked
        }()),
    ] { draw(siteWindow(for: question).0, name) }
    for (name, setup) in Setup.Step.allCases.map({ ("setup-\($0.rawValue + 1)", Setup(sample: $0)) }) + [
        ("setup-3-opened", Setup(sample: .chrome, isOpened: true)), ("setup-2-claude", Setup(sample: .agents, connected: ["Claude"])),
        ("setup-2-codex", Setup(sample: .agents, connected: ["Codex"])), ("setup-2-antigravity", Setup(sample: .agents, connected: ["Antigravity"])),
    ] {
        let view = NSHostingView(rootView: SetupView(setup: setup, finish: {}).background(Color(nsColor: .windowBackgroundColor)))
        view.setFrameSize(view.fittingSize)
        // Controls look switched off outside a window.
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        draw(view, name)
    }

    func draw(_ alert: NSAlert, _ name: String) {
        alert.layout()
        if let view = alert.window.contentView { draw(view, name) }
    }
    func draw(_ view: NSView, _ name: String) {
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
}
