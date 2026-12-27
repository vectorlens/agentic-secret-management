import Foundation
import Shared
import os

/// The way to the extension. Implemented by the connection, and by tests.
public protocol SiteLink: AnyObject {
    func send(_ message: JSON)
}

/// What the browser extension is asked to do for agents. The extension reports what it sees; every decision is made here.
public final class Sites {
    struct Limits {
        /// Below the 60 s after which some MCP clients give up on a tool call.
        var patience: TimeInterval = 45
        /// How long a browser may take to start and connect.
        var connecting: TimeInterval = 20
        var window: TimeInterval = 15 * 60
    }
    private static let mostTasks = 5
    private static let refusalLasts: TimeInterval = 60
    private static let finishedKept: TimeInterval = 30 * 60
    private static let mostReads: [SignInValue: Int] = [.username: 20, .password: 3, .otp: 3]

    private struct SavedLogin {
        var item: ItemName
        var websites: [Website]
        var details: LoginDetails
        var label: String { details.username.isEmpty ? item.title : "\(item.title) (\(line(details.username, limit: 80)))" }
    }

    private struct Target {
        var item: ItemName
        var websites: [Website]
        var field: String
        var overwrites: Bool
        /// Nothing says what the key looks like, so the person has to recognise it.
        var isUnclear: Bool
    }

    /// An open window in the browser and what it may do.
    private final class Window {
        enum Kind {
            case signIn(SavedLogin)
            case confirmation(SavedLogin)
            case save(Target)
            /// With every login saved for the site, to notice that the browser is signed in to another one.
            case twoFactor(SavedLogin, site: [SavedLogin])
            case recoveryCodes(SavedLogin)
        }
        let kind: Kind
        let link: SiteLink
        let ended = DispatchSemaphore(value: 0)
        /// Held while something is saved, so that a repeated message waits for the first one and is not saved twice.
        let saving = NSLock()
        // Guarded by the lock of `Sites`.
        var outcome: [String: JSON]?
        var reads: [SignInValue: Int] = [:]
        var codeGiven = false
        // Guarded by `saving`.
        var reference: String?
        var codeField: String?
        var isUnknown = false

        init(_ kind: Kind, _ link: SiteLink) { (self.kind, self.link) = (kind, link) }

        var websites: [Website] {
            switch kind {
            case .signIn(let login), .confirmation(let login), .twoFactor(let login, _), .recoveryCodes(let login): login.websites
            case .save(let target): target.websites
            }
        }
        var item: ItemName {
            switch kind {
            case .signIn(let login), .confirmation(let login), .twoFactor(let login, _), .recoveryCodes(let login): login.item
            case .save(let target): target.item
            }
        }
    }

    private final class Task {
        let id = UUID().uuidString.lowercased()
        let caller: Caller
        let page: Address
        let reason: String?
        let link: SiteLink
        let finished = DispatchGroup()
        // Guarded by the lock of `Sites`.
        var status: [String: JSON] = ["status": "awaiting_approval"]
        var window: Window?
        var login: SavedLogin?
        var entry: Entry
        var isGone = false
        /// The person disconnected the agent.
        var isEnded = false

        init(_ caller: Caller, _ page: Address, _ reason: String, _ link: SiteLink, _ action: Action) {
            (self.caller, self.page, self.link) = (caller, page, link)
            let reason = line(reason, limit: 200)
            self.reason = reason.isEmpty ? nil : reason
            entry = Entry(caller: caller, action: action)
            entry.caller.step = self.reason ?? caller.step
            entry.address = page.shown
        }
    }

    private struct Stop: Error { var status: [String: JSON] }

    private let source: LoginSource
    /// Shared with the command line, since reading a large account the first time takes a while.
    let catalog: Catalog
    private let gate: Gate
    private let journal: Journal
    private let limits: Limits
    /// The vault new accounts went to last time, by ID.
    private let vaultMemory: VaultMemory
    private let wakeBrowser: () -> Void
    private let lock = NSCondition()
    private var link: SiteLink?
    private var tasks: [String: Task] = [:]
    private var refusals: [String: Date] = [:]
    /// Why the last browser that tried to connect may not.
    private var turnedAwayFor: String?
    private let log = Logger(subsystem: Product.identifier, category: "sites")

    /// Called whenever the browser connects or leaves, on any thread.
    public var connectionChanged: ((Bool) -> Void)?
    public var isConnected: Bool { synced { link != nil } }
    public var problem: String? { synced { link == nil ? turnedAwayFor : nil } }
    func turnedAway(_ problem: String?) { synced { turnedAwayFor = problem } }

    public struct VaultMemory {
        var load: () -> String?
        var save: (String) -> Void
        public init(load: @escaping () -> String?, save: @escaping (String) -> Void) { (self.load, self.save) = (load, save) }
    }

    public convenience init(source: LoginSource, gate: Gate, journal: Journal, vaultMemory: VaultMemory, patience: TimeInterval = 45, connecting: TimeInterval = 20, wakeBrowser: @escaping () -> Void) {
        var limits = Limits()
        (limits.patience, limits.connecting) = (patience, connecting)
        self.init(source: source, gate: gate, journal: journal, vaultMemory: vaultMemory, limits: limits, wakeBrowser: wakeBrowser)
    }

    init(source: LoginSource, gate: Gate, journal: Journal, vaultMemory: VaultMemory, limits: Limits, wakeBrowser: @escaping () -> Void) {
        (self.source, self.gate, self.journal, self.vaultMemory) = (source, gate, journal, vaultMemory)
        (self.limits, self.wakeBrowser) = (limits, wakeBrowser)
        catalog = Catalog(source: source)
    }

    // MARK: Agents

    /// Starts what is asked, or waits for it. Answers after `patience` at the latest.
    /// `isAdmitted` is asked again when the task is registered: waiting for the browser gives the person time to disconnect the agent.
    func answer(_ request: SiteRequest, _ caller: Caller, isAdmitted: () -> Bool = { true }) throws -> Reply {
        let page: SitePage
        let action: Action
        switch request {
        case .wait(let id): return wait(for: try task(id, caller))
        case .confirmAccount(let id): return try confirm(try task(id, caller))
        case .login(let asked, _): (page, action) = (asked, .login)
        case .confirmIdentity(let asked, _): (page, action) = (asked, .confirmIdentity)
        case .createAccount(let asked, _, _): (page, action) = (asked, .createAccount)
        case .saveSecret(let asked, _, _, _, _): (page, action) = (asked, .saveSecret)
        case .enableTwoFactor(let asked, _, _, _): (page, action) = (asked, .enableTwoFactor)
        case .saveRecoveryCodes(let asked, _, _): (page, action) = (asked, .saveRecoveryCodes)
        }
        guard let address = Address(page.url), address.isFillable else { throw SourceError("url must be a full https address, without a username in it") }
        try check(request)
        if Self.showsWholeAddress(request), address.whole == nil { throw SourceError("this address is too long to show to the person; open a shorter one") }
        guard let link = connected() else {
            if let problem { throw SourceError("the browser extension may not connect: \(problem)") }
            throw SourceError("the browser extension is not connected. Ask the person to open Chrome, or to finish the Chrome step in \(Product.name)'s setup window")
        }
        let task = Task(caller, address, page.reason, link, action)
        let isAccepted = try synced {
            // In the same step as registering, so `endTasks` either finds the task or is seen here.
            guard isAdmitted() else { throw SourceError("the person disconnected this agent") }
            tasks = tasks.filter { !($0.value.isGone && $0.value.entry.at.timeIntervalSinceNow < -Self.finishedKept) }
            guard tasks.values.count(where: { !$0.isGone }) < Self.mostTasks else { return false }
            tasks[task.id] = task
            return true
        }
        guard isAccepted else { throw SourceError("too many browser tasks at once; wait for the others first") }
        task.finished.enter()
        Thread.detachNewThread { [self] in
            run(task, request)
            task.finished.leave()
        }
        return wait(for: task)
    }

    /// Where something changes or is confirmed, so the person has to see exactly which page it is.
    private static func showsWholeAddress(_ request: SiteRequest) -> Bool {
        switch request {
        case .confirmIdentity, .saveSecret, .enableTwoFactor, .saveRecoveryCodes: true
        case .login, .createAccount, .wait, .confirmAccount: false
        }
    }

    private func check(_ request: SiteRequest) throws {
        func texts(_ list: [String], _ most: Int) throws {
            guard list.count <= most, list.allSatisfy({ !$0.isEmpty && $0.count <= 60 }) else {
                throw SourceError("name at most \(most) buttons, each by its visible text of at most 60 characters")
            }
        }
        switch request {
        case .createAccount(_, let title, let profile):
            let values = [title, profile.username, profile.email, profile.firstName, profile.lastName, profile.company, profile.phone].compactMap { $0 }
            guard !title.isEmpty, !profile.username.isEmpty, values.allSatisfy({ $0.count <= 200 && $0 == line($0, limit: 201) }) else {
                throw SourceError("title and username are required, and each detail is one line of at most 200 characters")
            }
        case .saveSecret(_, let clicks, let prefix, _, let field):
            try texts(clicks, 5)
            guard !clicks.isEmpty, !field.isEmpty, field.count <= 100, (prefix ?? "").count <= 20 else { throw SourceError("clicks and field are required") }
        case .enableTwoFactor(_, _, let clicks, let finishClicks):
            try texts(clicks, 5)
            try texts(finishClicks, 3)
        case .saveRecoveryCodes(_, _, let clicks): try texts(clicks, 5)
        default: break
        }
    }

    private func task(_ id: String, _ caller: Caller) throws -> Task {
        guard let task = synced({ tasks[id] }), task.caller.process == caller.process else { throw SourceError("there is no such task") }
        return task
    }

    private func wait(for task: Task) -> Reply {
        _ = task.finished.wait(timeout: .now() + limits.patience)
        return .task(id: task.id, .object(synced { task.status }))
    }

    /// Only the agent can see whether the account works, and all this does is remove the "unconfirmed" tag.
    private func confirm(_ task: Task) throws -> Reply {
        let (login, status) = synced { (task.login, task.status["status"]?.string) }
        guard let login, status == "submitted" || status == "account_confirmed" else { throw SourceError("this task sent no form, so there is nothing to confirm") }
        if login.details.unconfirmed, status == "submitted" { try source.confirmLogin(login.item) }
        synced { task.status = ["status": "account_confirmed"] }
        return .task(id: task.id, ["status": "account_confirmed"])
    }

    /// A save in progress still goes through, since the site may already have changed.
    func endTasks(of agent: String) {
        synced {
            for task in tasks.values where task.caller.agent == agent {
                task.isEnded = true
                guard let window = task.window, window.outcome == nil else { continue }
                window.outcome = Self.ended
                window.ended.signal()
            }
        }
    }

    private func connected() -> SiteLink? {
        lock.lock()
        defer { lock.unlock() }
        if link == nil {
            lock.unlock()
            wakeBrowser()
            lock.lock()
        }
        let deadline = Date() + limits.connecting
        while link == nil, lock.wait(until: deadline) {}
        return link
    }

    // MARK: Tasks

    private func run(_ task: Task, _ request: SiteRequest) {
        var status: [String: JSON]
        do {
            switch request {
            case .login(_, let account): status = try login(task, account)
            case .confirmIdentity(_, let account): status = try confirmIdentity(task, account)
            case .createAccount(_, let title, let profile): status = try createAccount(task, title, profile)
            case .saveSecret(_, let clicks, let prefix, let query, let field): status = try saveSecret(task, clicks, prefix, query, field)
            case .enableTwoFactor(_, let account, let clicks, let finishClicks): status = try enableTwoFactor(task, account, clicks, finishClicks)
            case .saveRecoveryCodes(_, let account, let clicks): status = try saveRecoveryCodes(task, account, clicks)
            case .wait, .confirmAccount: return
            }
        } catch let stop as Stop { status = stop.status } catch let error as SourceError {
            status = ["status": "failed", "message": .string(line(error.message, limit: 300))]
        } catch {
            log.error("task failed: \(error)")
            status = ["status": "failed", "message": "something went wrong in the app; its log has the details"]
        }
        let entry = synced {
            task.status = status
            task.window = nil
            task.isGone = true
            let name = status["status"]?.string ?? ""
            if task.entry.outcome == .failed { task.entry.outcome = ["denied": .denied, "unanswered": .unanswered][name] ?? .failed }
            task.entry.note = [task.entry.note, name].compactMap { $0 }.joined(separator: "; ")
            task.entry.at = Date()
            return task.entry
        }
        journal.add(entry)
    }

    private func login(_ task: Task, _ account: String?) throws -> [String: JSON] {
        let logins = try savedLogins(task, account)
        let login = try pick(task, .login, logins, [])
        synced { task.login = login }
        return try open(task, .signIn(login), ["mode": "login"])
    }

    /// A code alone can confirm deleting something, so the person is asked about exactly this and not about signing in.
    private func confirmIdentity(_ task: Task, _ account: String?) throws -> [String: JSON] {
        let login = try pick(task, .confirmIdentity, try savedLogins(task, account), [.types])
        return try open(task, .confirmation(login), ["mode": "confirm"])
    }

    private func createAccount(_ task: Task, _ title: String, _ profile: SignupProfile) throws -> [String: JSON] {
        let existing = try logins(for: task.page).filter { $0.details.username.lowercased() == profile.username.lowercased() }
        guard existing.allSatisfy(\.details.unconfirmed) else { throw Stop(status: ["status": "already_registered"]) }
        let earlier = existing.first
        let vaults = try earlier.map { [$0.item.vault] } ?? catalog.readableVaults()
        guard let first = vaults.first else { throw SourceError("there is no vault to save the account in") }
        var details: [SiteQuestion.Detail] = [.username(profile.username)]
        if let email = profile.email, email != profile.username { details.append(.email(email)) }
        let personal = [profile.firstName, profile.lastName, profile.company, profile.phone].compactMap { $0 }
        if !personal.isEmpty { details.append(.personal(personal)) }
        if earlier != nil { details.append(.earlierPassword) }
        let last = vaultMemory.load()
        let choices = vaults.map { SiteQuestion.Choice(id: $0.id, label: title, vault: $0.name) }
        let chosen = try ask(task, .createAccount, details, choices, suggested: vaults.first { $0.id == last }?.id ?? first.id)
        guard let vault = vaults.first(where: { $0.id == chosen }) else { throw Stop(status: ["status": "denied"]) }

        var login: SavedLogin
        if let earlier { login = earlier } else {
            vaultMemory.save(vault.id)
            let item = try source.createLogin(in: vault, title: title, username: profile.username, website: task.page.origin)
            catalog.forget()
            login = SavedLogin(item: item, websites: [Website(url: task.page.origin, fill: .site)], details: LoginDetails(username: profile.username, unconfirmed: true))
        }
        login.details.unconfirmed = true
        synced {
            task.login = login
            task.entry.touch([login.item])
        }
        var known: [String: JSON] = ["username": .string(profile.username)]
        for (name, value) in [("email", profile.email), ("firstName", profile.firstName), ("lastName", profile.lastName), ("company", profile.company), ("phone", profile.phone)] {
            if let value { known[name] = .string(value) }
        }
        return try open(task, .signIn(login), ["mode": "signup", "profile": .object(known)])
    }

    private func saveSecret(_ task: Task, _ clicks: [String], _ prefix: String?, _ query: ItemQuery, _ field: String) throws -> [String: JSON] {
        let item = try catalog.find(query)
        let described = try source.describe(item)
        let websites = described.websites + described.addresses
        guard task.page.mayShowForm(of: websites) else {
            throw SourceError("the item \"\(item.title)\" is not saved for \(task.page.hostAndPort). If this is the right site, ask the person to add its address to the item in 1Password")
        }
        let field = line(field, limit: 100)
        let target = Target(item: item, websites: websites, field: field, overwrites: try source.wouldOverwrite(field, in: item), isUnclear: (prefix ?? "").isEmpty)
        let details: [SiteQuestion.Detail] = [.clicks(clicks), target.overwrites ? .overwrites(field) : .newField(field)]
        _ = try ask(task, .saveSecret, details, [.init(id: item.id, label: item.title, vault: item.vault.name)], suggested: item.id)
        synced { task.entry.touch([item]) }
        let start: [String: JSON] = ["mode": "save", "clicks": strings(clicks), "prefix": prefix.map(JSON.string) ?? .null]
        let window = Window(.save(target), task.link)
        let outcome = try open(task, window, start)
        return window.saving.withLock { window.reference }.map { ["status": "saved", "reference": .string($0)] } ?? outcome
    }

    private func enableTwoFactor(_ task: Task, _ account: String?, _ clicks: [String], _ finishClicks: [String]) throws -> [String: JSON] {
        let site = try logins(for: task.page)
        let named = Self.named(account, site)
        guard !named.isEmpty else { throw noLogin(task, account) }
        let open = named.filter { !$0.details.hasCode }
        guard !open.isEmpty else { throw SourceError("the saved login already has a two-factor code in 1Password") }
        var details: [SiteQuestion.Detail] = clicks.isEmpty && finishClicks.isEmpty ? [] : [.clicks(clicks + finishClicks)]
        details += [.alsoSaves(Self.recoveryCodes), .passwordIfAsked]
        let login = try pick(task, .enableTwoFactor, open, details)
        let window = Window(.twoFactor(login, site: site), task.link)
        let outcome = try self.open(task, window, ["mode": "twoFactor", "clicks": strings(clicks), "finishClicks": strings(finishClicks)])
        let (field, isUnknown) = window.saving.withLock { (window.codeField, window.isUnknown) }
        if outcome["status"] == "two_factor_on", let field {
            // The code works either way; without this it only keeps the "unconfirmed" label.
            try? source.confirmCode(field, of: login.item)
        } else if field != nil || isUnknown, outcome["status"] == "failed" {
            return ["status": "two_factor_unfinished", "message": outcome["message"] ?? ""]
        }
        return outcome
    }

    private func saveRecoveryCodes(_ task: Task, _ account: String?, _ clicks: [String]) throws -> [String: JSON] {
        let logins = try savedLogins(task, account)
        let details: [SiteQuestion.Detail] = (clicks.isEmpty ? [] : [.clicks(clicks)]) + [.overwrites(Self.recoveryCodes), .passwordIfAsked]
        let login = try pick(task, .saveRecoveryCodes, logins, details)
        return try open(task, .recoveryCodes(login), ["mode": "recoveryCodes", "clicks": strings(clicks)])
    }

    private static let recoveryCodes = "recovery codes"

    private func savedLogins(_ task: Task, _ account: String?) throws -> [SavedLogin] {
        let found = Self.named(account, try logins(for: task.page))
        guard !found.isEmpty else { throw noLogin(task, account) }
        return found
    }

    private func logins(for page: Address) throws -> [SavedLogin] {
        try catalog.logins(for: page).prefix(30).map { SavedLogin(item: $0.item, websites: $0.websites, details: try source.login($0.item)) }
    }

    private func noLogin(_ task: Task, _ account: String?) -> Stop {
        var status: [String: JSON] = ["status": "no_login_saved", "host": .string(task.page.hostAndPort)]
        if let account { status["account"] = .string(line(account, limit: 100)) }
        return Stop(status: status)
    }

    /// Whole words only, so "anna" does not pick "anna-shop".
    private static func named(_ account: String?, _ logins: [SavedLogin]) -> [SavedLogin] {
        guard let wanted = account?.trimmingCharacters(in: .whitespaces).lowercased(), !wanted.isEmpty else { return logins }
        let exact = logins.filter { $0.details.username.lowercased() == wanted }
        if !exact.isEmpty { return exact }
        return logins.filter { login in
            let title = login.item.title.lowercased()
            return title == wanted || title.split(whereSeparator: { $0.isWhitespace || "()/|,:".contains($0) }).contains(Substring(wanted))
        }
    }

    private func pick(_ task: Task, _ kind: SiteQuestion.Kind, _ logins: [SavedLogin], _ details: [SiteQuestion.Detail]) throws -> SavedLogin {
        let choices = logins.map { SiteQuestion.Choice(id: $0.item.id, label: $0.label, vault: $0.item.vault.name) }
        let chosen = try ask(task, kind, details, choices, suggested: choices.count == 1 ? choices[0].id : nil)
        guard let login = logins.first(where: { $0.item.id == chosen }) else { throw Stop(status: ["status": "denied"]) }
        synced { task.entry.touch([login.item]) }
        return login
    }

    /// Asks once per task. After a refusal, the same site stays quiet for a minute, so that nobody is worn down.
    private func ask(_ task: Task, _ kind: SiteQuestion.Kind, _ details: [SiteQuestion.Detail], _ choices: [SiteQuestion.Choice], suggested: String?) throws -> String {
        let subject = "\(task.caller.process) \(task.page.hostAndPort)"
        if let refused = synced({ refusals[subject] }), refused.timeIntervalSinceNow > -Self.refusalLasts { throw Stop(status: ["status": "denied"]) }
        let question = SiteQuestion(
            kind: kind, caller: task.caller, address: kind == .login || kind == .createAccount ? task.page.shown : task.page.whole ?? task.page.shown, reason: task.reason,
            details: details, choices: choices, suggested: suggested)
        switch gate.choose(question, cancelled: { [weak self] in self?.isOver(task) ?? true }, warned: { note(task, Entry.warned) }) {
        case .chosen(let id) where choices.contains { $0.id == id }:
            synced {
                task.entry.outcome = .approved
                task.status = ["status": "in_progress"]
            }
            return id
        case .chosen, .denied:
            synced { refusals[subject] = Date() }
            throw Stop(status: ["status": "denied"])
        case .none:
            throw Stop(status: synced { link === task.link } ? ["status": "unanswered"] : Self.disconnected)
        }
    }

    private static let disconnected: [String: JSON] = ["status": "failed", "message": "the browser disconnected; ask again"]

    private static let ended: [String: JSON] = ["status": "failed", "message": "the person disconnected this agent"]

    private func isOver(_ task: Task) -> Bool { !synced { link === task.link && !task.isEnded } || !task.caller.process.isRunning }

    private func open(_ task: Task, _ kind: Window.Kind, _ start: [String: JSON]) throws -> [String: JSON] { try open(task, Window(kind, task.link), start) }

    /// Returns when the extension is done with the window, or can no longer be.
    private func open(_ task: Task, _ window: Window, _ start: [String: JSON]) throws -> [String: JSON] {
        guard synced({
            guard link === task.link, !task.isEnded else { return false }
            task.window = window
            return true
        }) else { return synced { task.isEnded } ? Self.ended : Self.disconnected }
        var message = start
        (message["type"], message["taskId"], message["url"]) = ("start", .string(task.id), .string(task.page.text))
        task.link.send(.object(message))
        let isDone = window.ended.wait(timeout: .now() + limits.window) == .success
        synced { task.window = nil }
        // A save in progress decides how this ended.
        window.saving.withLock {}
        return isDone ? synced { window.outcome } ?? Self.disconnected : ["status": "timed_out"]
    }

    // MARK: The extension

    /// False while another browser is connected. The greeting goes out before any task can.
    func attach(_ new: SiteLink, greeting: JSON? = nil) -> Bool {
        lock.lock()
        guard link == nil else { lock.unlock(); return false }
        if let greeting { new.send(greeting) }
        link = new
        lock.broadcast()
        lock.unlock()
        connectionChanged?(true)
        return true
    }

    /// Ends every task of that connection. The next one starts with nothing.
    func detach(_ old: SiteLink) {
        lock.lock()
        guard link === old else { return lock.unlock() }
        link = nil
        for case let window? in tasks.values.map(\.window) where window.link === old && window.outcome == nil {
            window.outcome = Self.disconnected
            window.ended.signal()
        }
        lock.broadcast()
        lock.unlock()
        connectionChanged?(false)
    }

    /// Everything that comes from the extension after its greeting. Never blocks.
    func receive(_ message: JSON, from sender: SiteLink) {
        guard let id = message["taskId"]?.string else { return }
        let task = synced { tasks[id] }
        let window = synced { task?.window }.flatMap { $0.link === sender ? $0 : nil }
        if message["type"] == "finished" {
            guard let window, let outcome = Self.outcome(message["outcome"]) else { return }
            return synced {
                guard window.outcome == nil else { return }
                window.outcome = outcome
                window.ended.signal()
            }
        }
        guard let request = message["requestId"]?.string else { return }
        let isSecret = message["type"] == "needSecret"
        let time: TimeInterval
        switch message["type"]?.string {
        case "mayClick": time = 10
        case "needSecret": time = 30
        case "captured", "twoFactorSetup", "recoveryCodes": time = 180
        default: return
        }
        let once = Once()
        func reply(_ answer: JSON) {
            guard once.claim() else { return }
            sender.send(["type": isSecret ? "secret" : "verdict", "requestId": .string(request), isSecret ? "answer" : "verdict": answer])
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + time) {
            // Only a save can still go through after this, and then nobody knows.
            reply(isSecret ? ["status": "failed", "message": "1Password did not answer in time"] : Self.unknown)
        }
        Thread.detachNewThread { [self] in
            guard let task, let window else { return reply(isSecret ? ["status": "absent"] : Self.no("there is no such task")) }
            guard let page = message["origin"]?.string.flatMap({ Address($0) }), page.mayShowForm(of: window.websites) else {
                return reply(isSecret ? ["status": "site_mismatch", "address": .string(line(message["origin"]?.string ?? "", limit: 200))] : Self.no("the page is on another site"))
            }
            if isSecret { return reply(secret(task, window, page, message)) }
            if message["type"] == "mayClick" { return reply(["ok": true]) }
            reply(window.saving.withLock { save(task, window, page, message) })
        }
    }

    private static func no(_ message: String, declined: Bool = false) -> JSON { ["ok": false, "declined": .bool(declined), "message": .string(message)] }
    private static let unknown: JSON = ["ok": false, "declined": false, "unknown": true, "message": "it is not known whether this was saved; look in 1Password"]

    /// Only what the protocol allows, with texts that may come from the page cut short.
    private static func outcome(_ reported: JSON?) -> [String: JSON]? {
        let known: Set = [
            "submitted", "rejected", "code_only", "nothing_to_confirm", "cancelled", "timed_out", "site_mismatch", "failed", "not_saved", "two_factor_on", "two_factor_unfinished", "recovery_codes_saved",
        ]
        guard let status = reported?["status"]?.string, known.contains(status) else { return nil }
        var outcome: [String: JSON] = ["status": .string(status)]
        for name in ["page", "origin", "message", "recovery_codes", "codes_file"] {
            if let text = reported?[name]?.string { outcome[name] = .string(line(text, limit: 200)) }
        }
        if let count = reported?["count"]?.int { outcome["count"] = .int(count) }
        return outcome
    }

    private func secret(_ task: Task, _ window: Window, _ page: Address, _ message: JSON) -> JSON {
        let target = message["submitsTo"]?.string
        guard let address = target.flatMap({ Address($0) }), address.mayReceiveForm(of: window.websites) else {
            return ["status": "site_mismatch", "address": .string(line(target ?? "", limit: 200))]
        }
        guard let kind = message["kind"]?.string.flatMap(SignInValue.init) else { return ["status": "absent"] }
        let value: String?
        do {
            switch window.kind {
            case .signIn(let login):
                let mayRead = synced {
                    // A code on its own confirms something in an account that is already signed in; that is not a sign-in.
                    if kind == .otp, window.reads[.password] == nil { return false }
                    let count = window.reads[kind, default: 0]
                    window.reads[kind] = count + 1
                    return count < Self.mostReads[kind]!
                }
                value = mayRead ? try source.value(kind, of: login.item) : nil
            case .confirmation(let login):
                // Each at most once: one approval confirms one thing.
                let mayRead = synced {
                    guard kind != .username, window.reads[kind] == nil else { return false }
                    window.reads[kind] = 1
                    return true
                }
                value = mayRead ? try source.value(kind, of: login.item) : nil
            case .twoFactor(let login, _), .recoveryCodes(let login):
                let (field, isUnknown) = window.saving.withLock { (window.codeField, window.isUnknown) }
                if kind == .password {
                    // Once, for a site that asks again who is there. Not after the new secret is saved: from then on
                    // the password could confirm turning the protection off.
                    let mayRead = synced {
                        guard field == nil, !isUnknown, window.reads[.password] == nil else { return false }
                        window.reads[.password] = 1
                        return true
                    }
                    value = mayRead ? try source.value(.password, of: login.item) : nil
                } else {
                    // Only the code of the secret that this very window has just saved, and only once.
                    let mayRead = synced {
                        guard kind == .otp, field != nil, !window.codeGiven else { return false }
                        window.codeGiven = true
                        return true
                    }
                    value = mayRead ? try source.code(field!, of: login.item) : nil
                }
            case .save: value = nil
            }
        } catch { return ["status": "failed", "message": "1Password did not give the value"] }
        // The task may have ended while 1Password was answering.
        guard let value, synced({ task.window === window }) else { return ["status": "absent"] }
        if kind != .username { note(task, "\(kind.rawValue) to \(page.origin)") }
        return ["status": "value", "value": .string(value)]
    }

    private func save(_ task: Task, _ window: Window, _ page: Address, _ message: JSON) -> JSON {
        guard synced({ task.window === window }) else { return Self.no("the task has ended") }
        // The first attempt may have gone through, so it is not repeated.
        if window.isUnknown { return Self.unknown }
        func list(_ name: String) -> [String] { (message[name]?.array ?? []).compactMap(\.string).filter { $0.utf8.count <= 8192 }.prefix(20).map { $0 } }
        do {
            switch (message["type"]?.string, window.kind) {
            case ("captured", .save(let target)):
                if window.reference != nil { return ["ok": true] }
                var keys: [String] = []
                for value in list("values") where !keys.contains(value) && value.wholeMatch(of: /[\x21-\x7e]{16,8192}/) != nil { keys.append(value) }
                guard !keys.isEmpty else { return Self.no("nothing on the page looks like a key") }
                var key = keys[0]
                if keys.count > 1 || target.isUnclear || message["confirm"]?.bool == true {
                    guard let picked = pickKey(task, target, keys) else { return Self.no("no key was chosen", declined: true) }
                    key = picked
                }
                window.reference = try source.store(key, as: target.field, in: target.item, overwriting: target.overwrites)
                note(task, "saved \(target.field)")

            case ("twoFactorSetup", .twoFactor(let login, let site)):
                if window.codeField != nil { return ["ok": true] }
                let addresses = setupAddresses(list("candidates"), host: page.host)
                // Guessing wrong here would lock the person out, and they cannot tell two secrets apart either.
                guard addresses.count == 1 else { return Self.no("the page does not show exactly one two-factor secret") }
                if let problem = wrongAccount(task, login, site, account(inSetupAddress: addresses[0], host: page.host)) { return Self.no(problem) }
                window.codeField = try source.addCode(addresses[0], to: login.item)
                note(task, "saved two-factor secret")

            case ("recoveryCodes", .twoFactor(let login, _)), ("recoveryCodes", .recoveryCodes(let login)):
                if case .twoFactor = window.kind, window.codeField == nil { return Self.no("the two-factor secret comes first") }
                let codes = list("codes")
                guard !codes.isEmpty else { return Self.no("there are no codes") }
                _ = try source.store(codes.joined(separator: ", "), as: Self.recoveryCodes, in: login.item, overwriting: true)
                note(task, "saved recovery codes")

            default: return Self.no("this task saves nothing of the kind")
            }
            return ["ok": true]
        } catch let error as SourceError {
            if error.isUnsure {
                window.isUnknown = true
                return Self.unknown
            }
            return Self.no("1Password did not save it")
        } catch {
            window.isUnknown = true
            return Self.unknown
        }
    }

    private func pickKey(_ task: Task, _ target: Target, _ keys: [String]) -> String? {
        // Enough to tell two values apart, never enough to use one.
        let choices = keys.enumerated().map { SiteQuestion.Choice(id: "\($0)", label: "\($1.prefix(4))…\($1.suffix(2)) (\($1.count))", vault: target.item.vault.name) }
        let question = SiteQuestion(
            kind: .pickKey, caller: task.caller, address: task.page.shown, reason: nil, details: [.item(target.item.title), target.overwrites ? .overwrites(target.field) : .newField(target.field)],
            choices: choices, suggested: choices.count == 1 ? "0" : nil)
        guard case .chosen(let id) = gate.choose(question, cancelled: { [weak self] in self?.isOver(task) ?? true }), let index = Int(id), keys.indices.contains(index) else { return nil }
        return keys[index]
    }

    /// The code of one account saved with the login of another would lock the person out of the first.
    private func wrongAccount(_ task: Task, _ login: SavedLogin, _ site: [SavedLogin], _ named: String?) -> String? {
        guard let named, Self.named(named, [login]).isEmpty else { return nil }
        guard Self.named(named, site).isEmpty else { return "the browser is signed in to another account: \(named)" }
        let question = SiteQuestion(
            kind: .enableTwoFactor, caller: task.caller, address: task.page.shown, reason: task.reason, details: [.otherAccount(named)],
            choices: [.init(id: login.item.id, label: login.label, vault: login.item.vault.name)], suggested: login.item.id)
        if case .chosen = gate.choose(question, cancelled: { [weak self] in self?.isOver(task) ?? true }) { return nil }
        return "the page shows a code for the account \(named)"
    }

    private func note(_ task: Task, _ text: String) {
        synced {
            let notes = [task.entry.note, text].compactMap { $0 }.joined(separator: "; ")
            task.entry.note = String(notes.prefix(300))
        }
    }

    private func strings(_ list: [String]) -> JSON { .array(list.map(JSON.string)) }

    private func synced<T>(_ work: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try work()
    }
}

private final class Once {
    private let lock = NSLock()
    private var isTaken = false
    func claim() -> Bool { lock.withLock { defer { isTaken = true }; return !isTaken } }
}
