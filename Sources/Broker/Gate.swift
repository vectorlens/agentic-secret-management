import Foundation

public enum Action: String, Codable {
    case search, show, access, read, run, changeItem
    case login, confirmIdentity, createAccount, saveSecret, enableTwoFactor, saveRecoveryCodes
}

public struct Question {
    /// The window names every item, so that none hides behind "and 3 more".
    public static let mostItems = 12

    public var caller: Caller
    public var action: Action
    /// Only what no earlier answer covers.
    public var items: [ItemName]
    /// What `run` would start.
    public var program: String?
    public var review: Review?
    public var vaults: [VaultName] { items.reduce(into: []) { if !$0.contains($1.vault) { $0.append($1.vault) } } }
    /// Asked ahead of time, so consent for a single use would be used up by nothing.
    public var periods: (Breadth) -> [Period] {
        { breadth in
            var choices = Period.choices(for: breadth)
            if caller.sharesItsProcess, let session = choices.firstIndex(of: .session) { choices.insert(.hours(1), at: session) }
            return choices.filter { action != .access || $0 != .once }
        }
    }
    /// Chosen in advance.
    public var usualPeriod: Period { caller.sharesItsProcess ? .hours(1) : .session }

    public init(caller: Caller, action: Action, items: [ItemName], program: String? = nil) {
        (self.caller, self.action, self.items, self.program) = (caller, action, items, program)
    }
}

public enum Answer: Equatable { case allowed(Breadth, Period), denied, none }

public protocol Approver {
    /// Blocks until the person answers, `cancelled` turns true or time runs out.
    func ask(_ question: Question, until deadline: Date, cancelled: @escaping () -> Bool) -> Answer
    /// The same for something done on a website or to an item.
    func choose(_ question: SiteQuestion, until deadline: Date, cancelled: @escaping () -> Bool) -> SiteAnswer
}

struct Refusal: Error {
    enum Reason { case denied, unanswered, stopped, callerLeft }
    var reason: Reason
    var message = ""
}

/// Applies the rules and asks the person, one question at a time.
public final class Gate {
    private let approver: Approver
    private let reviewer: Reviewer?
    private let answerTime: TimeInterval
    private let state = NSLock()
    /// By agent process, which the kernel names; files that describe a session could be rewritten by an agent.
    private struct Holder: Hashable {
        var agent: String
        var process: ProcessName
        init(_ caller: Caller) { (agent, process) = (caller.agent, caller.process) }
    }
    private var consents: [Holder: [Consent]] = [:]
    private var denials: [String: Date] = [:]
    private let window = DispatchSemaphore(value: 1)

    /// An agent's command usually has two minutes, so the answer has to come before that.
    public init(approver: Approver, reviewer: Reviewer? = nil, answerTime: TimeInterval = 100) {
        (self.approver, self.reviewer, self.answerTime) = (approver, reviewer, answerTime)
    }

    /// Returns what was agreed to, or nil when an earlier answer covers the call. `warned` is called when the person sees a warning.
    func check(_ question: Question, cancelled: @escaping () -> Bool, warned: () -> Void = {}) throws -> Agreement? {
        let holder = Holder(question.caller)
        if left(question.items, holder).isEmpty { return nil }
        let subject = "\(holder.process)\n" + question.items.map(\.id).sorted().joined(separator: "\n")
        let deadline = Date() + answerTime
        while window.wait(timeout: .now() + 0.3) == .timedOut {
            if cancelled() { throw Refusal(reason: .callerLeft) }
            if Date() > deadline { throw unanswered }
        }
        defer { window.signal() }

        // The answer to the previous question may have settled this one.
        var open = question
        open.items = left(question.items, holder)
        if open.items.isEmpty { return nil }
        guard open.items.count <= Question.mostItems else {
            throw Refusal(reason: .stopped, message: "that is \(open.items.count) items at once, and the person can be asked about \(Question.mostItems) at most. Ask for fewer, only those the task needs")
        }
        if let denied = synced({ denials[subject] }), denied.timeIntervalSinceNow > -600 { throw refused }
        open.review = reviewer?.review(ReviewRequest(open), cancelled: cancelled)
        if case .doubt = open.review { warned() }
        if cancelled() { throw Refusal(reason: .callerLeft) }
        switch approver.ask(open, until: deadline, cancelled: cancelled) {
        case .allowed(let breadth, let period):
            remember(open, breadth, period)
            return Agreement(breadth: breadth, period: period)
        case .denied:
            synced { denials[subject] = Date() }
            throw refused
        case .none:
            throw cancelled() ? Refusal(reason: .callerLeft) : unanswered
        }
    }

    /// Consent to one thing on one website or to one change of an item. It is never remembered.
    func choose(_ question: SiteQuestion, cancelled: @escaping () -> Bool, warned: () -> Void = {}) -> SiteAnswer {
        let deadline = Date() + answerTime
        while window.wait(timeout: .now() + 0.3) == .timedOut {
            if cancelled() || Date() > deadline { return .none }
        }
        defer { window.signal() }
        var question = question
        question.review = ReviewRequest(question).flatMap { reviewer?.review($0, cancelled: cancelled) }
        if case .doubt = question.review { warned() }
        if cancelled() { return .none }
        return approver.choose(question, until: deadline, cancelled: cancelled)
    }

    /// How many sessions hold a consent that still counts.
    public var openSessions: Int {
        synced {
            let now = Date()
            consents = consents.compactMapValues { list in
                let valid = list.filter { $0.isValid(at: now) }
                return valid.isEmpty ? nil : valid
            }.filter { $0.key.process.isRunning }
            return consents.count
        }
    }

    public func revokeAll() { synced { consents = [:] } }
    func revoke(_ agent: String) { synced { consents = consents.filter { $0.key.agent != agent } } }

    var refused: Refusal {
        Refusal(reason: .denied, message: "The person said no to this use. Do not retry and do not look for a way around it; ask them in the conversation.")
    }
    var unanswered: Refusal {
        Refusal(reason: .unanswered, message: "Nobody answered the approval window. Ask the person in the conversation before trying again.")
    }

    private func left(_ items: [ItemName], _ holder: Holder) -> [ItemName] {
        let now = Date()
        let held = synced { consents[holder] ?? [] }
        return items.filter { item in !held.contains { $0.covers(item, at: now) } }
    }

    private func remember(_ question: Question, _ breadth: Breadth, _ period: Period) {
        let until: Date?
        switch period {
        case .once: return
        case .session: until = nil
        case .hours(let count): until = Date() + Double(count) * 3600
        }
        let scope: Consent.Scope =
            switch breadth {
            case .items: .items(Set(question.items.map(\.id)))
            case .vaults: .vaults(Set(question.vaults.map(\.id)))
            case .everything: .everything
            }
        synced { consents[Holder(question.caller), default: []].append(Consent(scope: scope, until: until)) }
    }

    private func synced<T>(_ work: () -> T) -> T {
        state.lock()
        defer { state.unlock() }
        return work()
    }
}

struct Agreement {
    var breadth: Breadth
    var period: Period

    /// In English, for the journal and the agent.
    var text: String {
        let what = switch breadth { case .items: "these items"; case .vaults: "their vaults"; case .everything: "everything" }
        return switch period {
        case .once: "\(what), once"
        case .session: "\(what), until the session ends"
        case .hours(let count): "\(what), for \(count) h"
        }
    }
}
