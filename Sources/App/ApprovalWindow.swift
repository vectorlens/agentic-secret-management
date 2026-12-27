import AppKit
import Broker
import LocalAuthentication

/// A window and then a finger on the sensor. Runs on the main thread; the asking thread waits.
final class ApprovalWindow: Approver {
    func ask(_ question: Question, until deadline: Date, cancelled: @escaping () -> Bool) -> Answer {
        run(Answer.none, denied: .denied, until: deadline, cancelled) {
            let (alert, choice) = Self.window(for: question)
            return (alert, { Self.reason(question, choice) }, { .allowed(choice.breadth, choice.period) })
        }
    }

    func choose(_ question: SiteQuestion, until deadline: Date, cancelled: @escaping () -> Bool) -> SiteAnswer {
        run(SiteAnswer.none, denied: .denied, until: deadline, cancelled) {
            let (alert, choice) = siteWindow(for: question)
            return (alert, { t("continue on %@", question.address) }, { choice.id.map { .chosen($0) } ?? .denied })
        }
    }

    private typealias Prepared<T> = (alert: NSAlert, reason: () -> String, allowed: () -> T)

    private func run<T>(_ unanswered: T, denied: T, until deadline: Date, _ cancelled: () -> Bool, _ prepare: @escaping () -> Prepared<T>) -> T {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var answer = unanswered
        var over = false
        let context = LAContext()
        func finish(_ value: T) {
            lock.lock()
            defer { lock.unlock() }
            if !over { (answer, over) = (value, true); done.signal() }
        }
        func isOver() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return over
        }
        onMain {
            // The caller may have left before the window's turn came.
            if isOver() { return }
            let (alert, reason, allowed) = prepare()
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn, !isOver() else { return finish(denied) }
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason()) { confirmed, _ in finish(confirmed ? allowed() : denied) }
        }
        while done.wait(timeout: .now() + 0.3) == .timedOut {
            guard cancelled() || Date() > deadline else { continue }
            finish(unanswered)
            context.invalidate()
            onMain { if NSApp.modalWindow != nil { NSApp.abortModal() } }
        }
        return answer
    }

    /// Also runs while a window waits for an answer, which the main dispatch queue does not.
    private func onMain(_ work: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.common, .modalPanel], block: work)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Shown by macOS after the app's name and "is trying to".
    private static func reason(_ question: Question, _ choice: ConsentChoice) -> String {
        let what = choice.breadth == .items ? names(question.items.map(\.title), limit: 3) : choice.scopeTitle
        return t("allow access: %@ (%@)", what, title(choice.period, question.caller))
    }

    static func window(for question: Question) -> (NSAlert, ConsentChoice) {
        let alert = NSAlert()
        let caller = question.caller
        let choice = ConsentChoice(question)
        alert.icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        alert.messageText = question.items.count == 1
            ? t("Let %@ use “%@”?", caller.agent, names(question.items.map(\.title), limit: 1))
            : t("Let %@ use these items?", caller.agent)
        alert.accessoryView = FactsView([
            Fact.check(question.review, caller),
            [
                Fact(question.items.count > 1 ? t("Items") : t("Item"), names(question.items.map(\.title), limit: Question.mostItems), .strong),
                Fact(question.vaults.count > 1 ? t("Vaults") : t("Vault"), names(question.vaults.map(\.name), limit: Question.mostItems), .strong),
                Fact(t("Secrets"), destination(question)),
            ],
            [Fact(t("Access to"), choice.scopes), Fact(t("For"), choice.periods)],
        ] + whoAsks(caller, caller.step))
        addButtons(alert)
        return (alert, choice)
    }

    private static func destination(_ question: Question) -> String {
        switch question.action {
        case .run: t("go to the program %@", question.program ?? "")
        case .read: t("go to a command the agent chose")
        case .access: t("can be used by the agent’s commands")
        default: t("not shown")
        }
    }
}

func whoAsks(_ caller: Caller, _ reason: String?) -> [[Fact]] {
    [
        [
            Fact(t("Project"), caller.project ?? t("no project"), caller.project == nil ? .normal : .strong),
            Fact(t("Session"), line(caller.title, limit: 80), .strong),
        ],
        [
            reason.map { Fact(t("Agent says"), "“\(line($0, limit: 160))”", .quiet) },
            caller.task.map { Fact(t("You said"), "“\(line($0, limit: 120))”", .quiet) },
        ].compactMap { $0 },
    ]
}

func addButtons(_ alert: NSAlert) {
    alert.addButton(withTitle: t("Allow"))
    // Return must not approve something the person was typing over.
    alert.buttons[0].keyEquivalent = ""
    alert.addButton(withTitle: t("Don’t Allow")).keyEquivalent = "\u{1b}"
    alert.window.level = .floating
}

/// How much and for how long. The narrowest scope is chosen in advance.
final class ConsentChoice: NSObject {
    let scopes = NSPopUpButton(frame: .zero, pullsDown: false)
    let periods = NSPopUpButton(frame: .zero, pullsDown: false)
    private let question: Question
    private var offered: [Period] = []

    init(_ question: Question) {
        self.question = question
        super.init()
        let vaults = names(question.vaults.map(\.name), limit: 3)
        for title in [
            question.items.count == 1 ? t("Only this item") : t("Only these items (%d)", question.items.count),
            question.vaults.count == 1 ? t("The whole vault %@", vaults) : t("Whole vaults: %@", vaults),
            t("All of 1Password"),
        ] { scopes.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: "")) }
        for button in [scopes, periods] { button.widthAnchor.constraint(equalToConstant: FactsView.contentWidth).isActive = true }
        scopes.target = self
        scopes.action = #selector(scopeChanged)
        scopeChanged()
    }

    var breadth: Breadth { Breadth.allCases[max(0, scopes.indexOfSelectedItem)] }
    var period: Period { offered[max(0, periods.indexOfSelectedItem)] }
    var scopeTitle: String { scopes.titleOfSelectedItem ?? "" }

    @objc private func scopeChanged() {
        offered = question.periods(breadth)
        periods.removeAllItems()
        periods.addItems(withTitles: offered.map { title($0, question.caller) })
        periods.selectItem(at: offered.firstIndex(of: question.usualPeriod) ?? 0)
    }
}

private func title(_ period: Period, _ caller: Caller) -> String {
    switch period {
    case .once: t("This one time")
    case .session: caller.sharesItsProcess ? t("Until %@ quits", caller.agent) : t("Until the session ends")
    case .hours(1): t("One hour")
    case .hours(let count): t("%d hours", count)
    }
}

private func names(_ all: [String], limit: Int) -> String {
    all.prefix(limit).map { line($0, limit: 60) }.joined(separator: ", ") + (all.count > limit ? " " + t("and %d more", all.count - limit) : "")
}
