import Foundation
import Shared
import Testing

@testable import Broker

/// Two logins for example.com and a key without a value.
final class FakeLogins: LoginSource {
    private let lock = NSLock()
    let vaultA = VaultName(id: "a", name: "Work")
    let vaultB = VaultName(id: "b", name: "Mine")
    var usernames = ["shop": "me@example.com"]
    var titles = ["shop": "Shop"]
    var saved: [String] = []
    var failure: SourceError?
    var overwrites = true

    func vaults() -> [ListedVault] { [ListedVault(vault: vaultA, version: 1), ListedVault(vault: vaultB, version: 1, isPersonal: true)] }
    func items(in vault: VaultName) -> [ListedItem] {
        guard vault == vaultA else { return [] }
        return titles.sorted { $0.key < $1.key }.map { ListedItem(id: $0.key, title: $0.value, category: "Login", websites: [Website(url: "https://example.com", fill: .site)], tags: []) }
    }
    func describe(_ item: ItemName) -> DescribedItem { DescribedItem(category: "Login", websites: [Website(url: "https://example.com", fill: .site)], fields: [], files: []) }
    func resolve(_ secrets: [(item: ItemName, field: String)]) -> [String] { [] }
    func login(_ item: ItemName) -> LoginDetails { LoginDetails(username: usernames[item.id] ?? "") }
    func value(_ kind: SignInValue, of item: ItemName) -> String? { "\(kind.rawValue) of \(item.id)" }
    func createLogin(in vault: VaultName, title: String, username: String, website: String) -> ItemName {
        add("login \(username) \(website) in \(vault.id)")
        return ItemName(id: "new", title: title, vault: vault)
    }
    func confirmLogin(_ item: ItemName) { add("confirmed \(item.id)") }
    func wouldOverwrite(_ field: String, in item: ItemName) -> Bool { overwrites }
    func store(_ value: String, as field: String, in item: ItemName, overwriting: Bool) throws -> String {
        if let failure { throw failure }
        add("\(field)=\(value)")
        return "op://a/\(item.id)/f"
    }
    func addCode(_ address: String, to item: ItemName) -> String { add("code"); return "c1" }
    func code(_ field: String, of item: ItemName) -> String? { "123456" }
    func confirmCode(_ field: String, of item: ItemName) { add("code confirmed") }
    private func add(_ text: String) { lock.withLock { saved.append(text) } }
}

final class FakeExtension: SiteLink {
    private let condition = NSCondition()
    private var sent: [JSON] = []

    func send(_ message: JSON) {
        condition.withLock {
            sent.append(message)
            condition.broadcast()
        }
    }

    /// Waits for the first message that matches.
    func first(_ matches: (JSON) -> Bool) -> JSON? {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date() + 10
        while true {
            if let found = sent.first(where: matches) { return found }
            if !condition.wait(until: deadline) { return nil }
        }
    }
    var starts: Int { condition.withLock { sent.count { $0["type"] == "start" } } }
}

/// A browser with the extension in it, and a person who answers as told.
final class Browsing: Approver {
    let source = FakeLogins()
    let link = FakeExtension()
    let journal: Journal
    var sites: Sites!
    var asked: [SiteQuestion] = []
    var answers: [SiteAnswer]
    private var requests = 0

    init(_ answers: SiteAnswer..., connected: Bool = true) throws {
        self.answers = answers
        journal = try Journal(folder: NSTemporaryDirectory() + "keychaperone-" + UUID().uuidString)
        sites = Sites(source: source, gate: Gate(approver: self), journal: journal, vaultMemory: .init(load: { nil }, save: { _ in }), limits: .init(patience: 0.2, connecting: 0.2), wakeBrowser: {})
        if connected { #expect(sites.attach(link)) }
    }

    func ask(_ question: Question, until deadline: Date, cancelled: @escaping () -> Bool) -> Answer { .none }
    func choose(_ question: SiteQuestion, until deadline: Date, cancelled: @escaping () -> Bool) -> SiteAnswer {
        asked.append(question)
        if !answers.isEmpty { return answers.removeFirst() }
        while !cancelled() { usleep(10_000) }
        return .none
    }

    /// With `answered`, returns once the person's answer has had its effect, however slow this Mac is right now.
    func start(_ request: SiteRequest, answered: Bool = true) throws -> (id: String, status: JSON) {
        guard case .task(let id, var status) = try sites.answer(request, caller) else { throw SourceError("no task") }
        for _ in 0..<50 where answered && status == ["status": "awaiting_approval"] {
            if case .task(_, let next) = try sites.answer(.wait(task: id), caller) { status = next }
        }
        return (id, status)
    }

    func report(_ type: String, _ task: String, _ more: [String: JSON]) -> JSON? {
        requests += 1
        let request = JSON.string("r\(requests)")
        var message = more
        (message["type"], message["taskId"], message["requestId"]) = (.string(type), .string(task), request)
        sites.receive(.object(message), from: link)
        let answer = link.first { $0["requestId"] == request }
        return answer?["answer"] ?? answer?["verdict"]
    }

    func secret(_ task: String, _ kind: String, from origin: String = "https://example.com", to target: String = "https://example.com") -> String? {
        report("needSecret", task, ["kind": .string(kind), "origin": .string(origin), "submitsTo": .string(target)])?["status"]?.string
    }

    func finish(_ task: String, _ outcome: JSON) throws -> JSON {
        sites.receive(["type": "finished", "taskId": .string(task), "outcome": outcome], from: link)
        guard case .task(_, let status) = try sites.answer(.wait(task: task), caller) else { throw SourceError("no task") }
        return status
    }
}

private let page = SitePage(url: "https://example.com/login", reason: "check the orders")
private let key: JSON = "sk-test-0123456789abcdef"

/// One at a time: these tests block their threads, and together they would leave none for the work they wait for.
@Suite(.serialized) struct Websites {
    @Test func aPasswordGoesOnlyToTheSavedSiteWhileTheWindowIsOpen() throws {
        let browsing = try Browsing(.chosen("shop"))
        let (task, status) = try browsing.start(.login(page, account: nil))
        #expect(status == ["status": "in_progress"])
        #expect(browsing.link.first { $0["type"] == "start" }?["url"] == "https://example.com/login")
        #expect(browsing.secret(task, "otp") == "absent", "a code alone is not a sign-in")
        #expect(browsing.secret(task, "password", from: "https://evil.net") == "site_mismatch")
        #expect(browsing.secret(task, "password", to: "https://evil.net") == "site_mismatch")
        #expect(browsing.secret(task, "password", to: "https://auth.example.com") == "value")
        #expect(browsing.secret(task, "otp") == "value")
        #expect(try browsing.finish(task, ["status": "submitted", "page": "example.com/home", "extra": "x"]) == ["status": "submitted", "page": "example.com/home"])
        #expect(browsing.secret(task, "password") == "absent")
        let entry = try #require(browsing.journal.entries(since: .distantPast).last)
        #expect(entry.outcome == .approved && entry.address == "example.com/login" && entry.items == ["Shop"])
        #expect(entry.note == "password to https://example.com; otp to https://example.com; submitted")
    }

    @Test func aPasswordIsReadThreeTimesAtMost() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.login(page, account: nil)).id
        #expect((0..<4).map { _ in browsing.secret(task, "password") } == ["value", "value", "value", "absent"])
    }

    @Test func aRefusalSilencesTheSiteForAWhile() throws {
        let browsing = try Browsing(.denied)
        for _ in 0..<2 { #expect(try browsing.start(.login(page, account: nil)).status == ["status": "denied"]) }
        #expect(browsing.asked.count == 1)
        #expect(browsing.link.starts == 0)
    }

    @Test func onlyTheNamedAccountIsOffered() throws {
        let browsing = try Browsing(.denied)
        browsing.source.titles = ["shop": "Shop", "anna": "Shop - anna-x"]
        browsing.source.usernames = ["shop": "me@example.com", "anna": "a@example.com"]
        #expect(try browsing.start(.login(page, account: "anna")).status["status"] == "no_login_saved")
        #expect(browsing.asked.isEmpty)
        _ = try browsing.start(.login(page, account: "Anna-X"))
        #expect(browsing.asked[0].choices.map(\.id) == ["anna"])
    }

    @Test func noneOfSeveralAccountsIsSuggested() throws {
        let browsing = try Browsing(.denied)
        browsing.source.titles = ["shop": "Shop", "anna": "Shop"]
        _ = try browsing.start(.login(page, account: nil))
        #expect(browsing.asked[0].choices.count == 2 && browsing.asked[0].suggested == nil)
    }

    @Test func aNewAccountIsSavedBeforeThePageSeesIt() throws {
        let browsing = try Browsing(.chosen("b"))
        let profile = SignupProfile(username: "new@example.com", email: "other@evil.net", firstName: nil, lastName: nil, company: nil, phone: nil)
        let task = try browsing.start(.createAccount(page, title: "Shop", profile)).id
        #expect(browsing.asked[0].details == [.username("new@example.com"), .email("other@evil.net")])
        #expect(browsing.asked[0].suggested == "b", "the person's own vault")
        #expect(browsing.source.saved == ["login new@example.com https://example.com in b"])
        #expect(try browsing.finish(task, ["status": "submitted", "page": "x"])["status"] == "submitted")
        _ = try browsing.sites.answer(.confirmAccount(task: task), caller)
        #expect(browsing.source.saved.last == "confirmed new")
        #expect(throws: SourceError.self) { try browsing.sites.answer(.wait(task: task), otherCaller) }
    }

    @Test func aKeyIsTakenOnlyFromTheItemsSite() throws {
        let browsing = try Browsing(.chosen("shop"), .denied, .chosen("1"))
        let elsewhere = SitePage(url: "https://evil.net/keys", reason: "")
        let query = ItemQuery(item: "Shop")
        #expect(try browsing.start(.saveSecret(elsewhere, clicks: ["Create"], prefix: nil, item: query, field: "token")).status["status"] == "failed")
        #expect(browsing.asked.isEmpty)
        let task = try browsing.start(.saveSecret(page, clicks: ["Create"], prefix: nil, item: query, field: "token")).id
        #expect(browsing.asked[0].details == [.clicks(["Create"]), .overwrites("token")])
        func capture(_ origin: String, _ values: [JSON], _ confirm: Bool) -> JSON? { browsing.report("captured", task, ["origin": .string(origin), "values": .array(values), "confirm": .bool(confirm)]) }
        #expect(capture("https://evil.net", [key], false)?["ok"] == false)
        #expect(capture("https://example.com", ["short"], false)?["ok"] == false)
        #expect(capture("https://example.com", [key], true)?["declined"] == true)
        #expect(browsing.asked[1].choices[0].label == "sk-t…ef (24)")
        #expect(capture("https://example.com", ["another-value-0123456789", key], false)?["ok"] == true)
        #expect(capture("https://example.com", ["another-value-0123456789"], false)?["ok"] == true)
        #expect(browsing.source.saved == ["token=sk-test-0123456789abcdef"])
        #expect(try browsing.finish(task, ["status": "cancelled"]) == ["status": "saved", "reference": "op://a/shop/f"])
    }

    @Test func aSaveWithAnUnknownEndIsNotRepeated() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.saveSecret(page, clicks: ["Create"], prefix: nil, item: ItemQuery(item: "Shop"), field: "token")).id
        browsing.source.failure = SourceError("no answer", isUnsure: true)
        let message: [String: JSON] = ["origin": "https://example.com", "values": [key], "confirm": false]
        #expect(browsing.report("captured", task, message)?["unknown"] == true)
        browsing.source.failure = nil
        #expect(browsing.report("captured", task, message)?["unknown"] == true)
        #expect(browsing.source.saved.isEmpty)
    }

    @Test func givesOnlyTheTwoFactorCodeItHasJustSavedAndOnce() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.enableTwoFactor(page, account: nil, clicks: [], finishClicks: [])).id
        func setup(_ origin: String, _ candidates: [JSON]) -> JSON? { browsing.report("twoFactorSetup", task, ["origin": .string(origin), "candidates": .array(candidates)])?["ok"] }
        #expect(browsing.secret(task, "otp") == "absent")
        #expect(setup("https://evil.net", ["JBSWY3DPEHPK3PXP"]) == false)
        #expect(setup("https://example.com", ["JBSWY3DPEHPK3PXP", "MFRGGZDFMZTWQ2LK"]) == false)
        #expect(setup("https://example.com", ["otpauth://totp/x?secret=JBSWY3DPEHPK3PXP", "jbsw y3dp ehpk 3pxp"]) == true)
        #expect(browsing.secret(task, "password") == "absent")
        #expect(browsing.secret(task, "otp") == "value")
        #expect(browsing.secret(task, "otp") == "absent")
        #expect(try browsing.finish(task, ["status": "two_factor_on", "recovery_codes": "not_found"])["status"] == "two_factor_on")
        #expect(browsing.source.saved == ["code", "code confirmed"])
    }

    @Test(arguments: [("me@example.com", 1, true), ("somebody", 2, false), ("anna", 1, false)])
    func aCodeOfAnotherAccountIsNotSaved(_ named: String, _ questions: Int, _ isSaved: Bool) throws {
        let browsing = try Browsing(.chosen("shop"), .denied)
        browsing.source.titles["anna"] = "Shop anna"
        browsing.source.usernames["anna"] = "anna"
        let task = try browsing.start(.enableTwoFactor(page, account: "me@example.com", clicks: [], finishClicks: [])).id
        let verdict = browsing.report("twoFactorSetup", task, ["origin": "https://example.com", "candidates": [.string("otpauth://totp/Shop:\(named)?secret=JBSWY3DPEHPK3PXP")]])
        #expect(verdict?["ok"] == .bool(isSaved))
        #expect(browsing.asked.count == questions)
    }

    @Test func aDisconnectEndsTheTask() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.login(page, account: nil)).id
        browsing.sites.detach(browsing.link)
        guard case .task(_, let status) = try browsing.sites.answer(.wait(task: task), caller) else { return }
        #expect(status["status"] == "failed")
        #expect(browsing.secret(task, "password") == "absent")
    }

    @Test func aDisconnectClosesTheQuestion() throws {
        let browsing = try Browsing()
        let task = try browsing.start(.login(page, account: nil), answered: false).id
        browsing.sites.detach(browsing.link)
        guard case .task(_, let status) = try browsing.sites.answer(.wait(task: task), caller) else { return }
        #expect(status["status"] == "failed")
    }

    @Test func withoutABrowserNobodyIsAsked() throws {
        let browsing = try Browsing(connected: false)
        #expect(throws: SourceError.self) { try browsing.start(.login(page, account: nil)) }
        #expect(browsing.asked.isEmpty)
    }

    @Test func sixTasksAtOnceAreTooMany() throws {
        let browsing = try Browsing()
        for _ in 0..<5 { _ = try browsing.start(.login(page, account: nil), answered: false) }
        #expect(throws: SourceError.self) { try browsing.start(.login(page, account: nil)) }
    }
}
