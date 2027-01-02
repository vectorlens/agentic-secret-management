import AppKit
import Broker

/// The question before something happens on a website or to an item.
func siteWindow(for question: SiteQuestion) -> (NSAlert, SiteChoice) {
    let alert = NSAlert()
    let host = String(question.address.prefix { $0 != "/" })
    let agent = question.caller.agent
    alert.icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    alert.messageText =
        switch question.kind {
        case .login: t("Let %@ sign in to %@?", agent, host)
        case .confirmIdentity: t("Let %@ confirm on %@ that it is you?", agent, host)
        case .createAccount: t("Let %@ create an account on %@?", agent, host)
        case .saveSecret: t("Let %@ create a key on %@?", agent, host)
        case .enableTwoFactor: t("Let %@ turn on two-factor codes on %@?", agent, host)
        case .saveRecoveryCodes: t("Let %@ save the recovery codes from %@?", agent, host)
        case .pickKey: t("Which of these is the key?")
        case .changeItem: t("Let %@ change “%@”?", agent, line(question.choices[0].label, limit: 60))
        }
    let choice = SiteChoice(question)
    addButtons(alert)
    choice.allow = alert.buttons[0]
    let first = question.choices[0]
    let isOnly = question.choices.count == 1
    var subjects = question.address.isEmpty ? [] : [Subject(symbol: "globe", title: question.address)]
    if isOnly || question.kind == .createAccount { subjects.append(.init(symbol: "key.fill", title: first.label, place: isOnly ? first.vault : nil)) }
    let toChoose = isOnly ? [] : [Fact(question.kind == .createAccount ? t("Save in") : question.kind == .pickKey ? t("Key") : t("Account"), choice.list)]
    alert.informativeText = whoAsks(question.caller)
    alert.accessoryView = FactsView(subjects, question.review, question.caller, [why(question.caller, question.reason), question.details.map(fact) + toChoose])
    return (alert, choice)
}

private func fact(_ detail: SiteQuestion.Detail) -> Fact {
    switch detail {
    case .username(let name): Fact(t("Username"), line(name, limit: 100), .strong)
    case .email(let address): Fact(t("Email"), line(address, limit: 100), .strong)
    case .personal(let values): Fact(t("Details"), line(values.joined(separator: ", "), limit: 300))
    case .earlierPassword: Fact(t("Password"), t("from an earlier attempt that was not finished"))
    case .clicks(let labels): Fact(t("Presses"), labels.map { "“\(line($0, limit: 60))”" }.joined(separator: ", "), .strong)
    case .newField(let name): Fact(t("Field"), t("%@ (new)", line(name, limit: 80)), .strong)
    case .overwrites(let name): Fact(t("Field"), t("%@: replaces what is there now", line(name, limit: 80)), .warning)
    case .alsoSaves(let name): Fact(t("Also saves"), t("%@, if the page shows them; they replace earlier ones", t(name)))
    case .passwordIfAsked: Fact(t("Password"), t("typed once, if the site asks for it again"))
    case .types: Fact(t("Types"), t("the two-factor code and the password, each once and only if the site asks"))
    case .item(let title): Fact(t("Item"), line(title, limit: 100), .strong)
    case .siteNotInItem: Fact(t("Note"), t("this item has no address of this site"))
    case .otherAccount(let name): Fact(t("Careful"), t("the page shows a code for the account “%@”. Allow only if it is the same account", line(name, limit: 100)), .warning)
    case .edit(let field):
        Fact(t("Field"), field.was.map { t("%@: “%@” instead of “%@”", field.label, field.value, line($0, limit: 200)) } ?? t("%@: “%@” (new)", field.label, field.value), .strong)
    case .newTitle(let title): Fact(t("New name"), title, .strong)
    case .newWebsite(let host): Fact(t("Website"), t("%@: its password can then be typed there", host), .warning)
    }
}

/// One of several accounts, vaults or keys.
final class SiteChoice: NSObject {
    let list = NSPopUpButton(frame: .zero, pullsDown: false)
    weak var allow: NSButton? { didSet { changed() } }
    private let question: SiteQuestion

    init(_ question: SiteQuestion) {
        self.question = question
        super.init()
        let isVault = question.kind == .createAccount
        if question.suggested == nil {
            list.menu?.addItem(NSMenuItem(title: isVault ? t("Choose a vault") : t("Choose one"), action: nil, keyEquivalent: ""))
        }
        for choice in question.choices {
            // Not `addItem(withTitle:)`, which removes an earlier one with the same title.
            list.menu?.addItem(NSMenuItem(title: line(isVault ? choice.vault : "\(choice.label), \(choice.vault)", limit: 120), action: nil, keyEquivalent: ""))
        }
        if let index = question.choices.firstIndex(where: { $0.id == question.suggested }) { list.selectItem(at: index) }
        list.widthAnchor.constraint(equalToConstant: FactsView.contentWidth).isActive = true
        list.target = self
        list.action = #selector(changed)
    }

    var id: String? {
        if question.choices.count == 1 { return question.choices[0].id }
        let index = list.indexOfSelectedItem - (question.suggested == nil ? 1 : 0)
        return question.choices.indices.contains(index) ? question.choices[index].id : nil
    }

    @objc private func changed() { allow?.isEnabled = id != nil }
}
