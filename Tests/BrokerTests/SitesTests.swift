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
    /// What describing an item gives instead of its website.
    var addresses: [Website]?

    func vaults() -> [ListedVault] { [ListedVault(vault: vaultA, version: 1), ListedVault(vault: vaultB, version: 1, isPersonal: true)] }
    func items(in vault: VaultName) -> [ListedItem] {
        guard vault == vaultA else { return [] }
        return titles.sorted { $0.key < $1.key }.map { ListedItem(id: $0.key, title: $0.value, category: "Login", websites: [Website(url: "https://example.com", fill: .site)], tags: []) }
    }
    func describe(_ item: ItemName) -> DescribedItem { DescribedItem(category: "Login", websites: addresses == nil ? [Website(url: "https://example.com", fill: .site)] : [], addresses: addresses ?? [], fields: [], files: []) }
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
    func preview(_ edit: ItemEdit, of item: ItemName) -> ItemEdit { edit }
    func apply(_ edit: ItemEdit, to item: ItemName) {}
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
        journal = try Journal(folder: NSTemporaryDirectory() + "agentic-secret-management-" + UUID().uuidString)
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

    @Test func disconnectingTheAgentEndsItsWindow() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.login(page, account: nil)).id
        browsing.sites.endTasks(of: "Someone else")
        #expect(browsing.secret(task, "password") == "value")
        browsing.sites.endTasks(of: caller.agent)
        #expect(try browsing.finish(task, ["status": "submitted"])["message"] == "the person disconnected this agent")
        #expect(browsing.secret(task, "password") == "absent")
    }

    @Test func disconnectingTheAgentClosesItsQuestion() throws {
        let browsing = try Browsing()
        let task = try browsing.start(.login(page, account: nil), answered: false).id
        while browsing.asked.isEmpty { usleep(10_000) }
        browsing.sites.endTasks(of: caller.agent)
        #expect(try browsing.finish(task, ["status": "submitted"]) == ["status": "unanswered"])
        #expect(browsing.link.starts == 0)
    }

    @Test func anAgentDisconnectedWhileChromeWasStartingAsksNothing() throws {
        let browsing = try Browsing(.chosen("shop"))
        #expect(throws: SourceError("the person disconnected this agent")) { try browsing.sites.answer(.login(page, account: nil), caller) { false } }
        #expect(browsing.asked.isEmpty && browsing.link.starts == 0)
    }

    @Test func theJournalDoesNotKeepWhatThePersonWrote() throws {
        let journal = try Journal(folder: NSTemporaryDirectory() + "agentic-secret-management-" + UUID().uuidString)
        var talkative = caller
        talkative.task = "the password is hunter2"
        journal.add(Entry(caller: talkative, action: .search))
        let entry = try #require(journal.entries(since: .distantPast).last)
        #expect(entry.caller.title == caller.title && entry.caller.task == nil)
    }

    @Test func aKeyMayGoToAnyItemAndTheWindowSaysWhenTheSiteIsNotInIt() throws {
        let save = { SiteRequest.saveSecret(SitePage(url: $0, reason: "a key"), clicks: ["Create"], prefix: "sk-", item: ItemQuery("shop")!, field: "key") }
        let browsing = try Browsing(.chosen("shop"), .chosen("shop"))
        browsing.source.addresses = [Website(url: "https://api.example.com", fill: .host)]
        #expect(try browsing.start(save("https://api.example.com/keys")).status == ["status": "in_progress"])
        #expect(!browsing.asked[0].details.contains(.siteNotInItem), "named in a field of the item")
        let task = try browsing.start(save("https://example.com/keys")).id
        #expect(browsing.asked[1].details.contains(.siteNotInItem))
        func capture(_ origin: String) -> JSON? { browsing.report("captured", task, ["origin": .string(origin), "values": [key], "confirm": false])?["ok"] }
        #expect(capture("https://api.example.com") == false, "in the item, but not what the person approved")
        #expect(browsing.secret(task, "password") == "absent")
        #expect(capture("https://example.com") == true)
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

    @Test func aKeyIsTakenOnlyFromTheApprovedSite() throws {
        let browsing = try Browsing(.chosen("shop"), .denied, .chosen("1"))
        let query = ItemQuery(item: "Shop")
        let task = try browsing.start(.saveSecret(page, clicks: ["Create"], prefix: "sk-", item: query, field: "token")).id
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

    @Test func withoutAPrefixThePersonRecognisesTheKey() throws {
        let browsing = try Browsing(.chosen("shop"), .denied, .chosen("0"))
        let task = try browsing.start(.saveSecret(page, clicks: ["Create"], prefix: nil, item: ItemQuery(item: "Shop"), field: "token")).id
        func capture(_ value: JSON) -> JSON? { browsing.report("captured", task, ["origin": "https://example.com", "values": [value], "confirm": false]) }
        #expect(capture("AKIAIOSFODNN7EXAMPLE")?["declined"] == true, "only the ID of the key")
        #expect(capture(key)?["ok"] == true)
        #expect(browsing.source.saved == ["token=sk-test-0123456789abcdef"])
    }

    @Test func thePersonSeesTheWholeAddressWhereButtonsArePressed() throws {
        let browsing = try Browsing(.denied, .denied)
        func save(_ url: String) throws { _ = try browsing.start(.saveSecret(SitePage(url: url, reason: ""), clicks: ["Create"], prefix: nil, item: ItemQuery(item: "Shop"), field: "token")) }
        try save("https://example.com/new?scopes=admin#/danger")
        #expect(browsing.asked[0].address == "example.com/new?scopes=admin#/danger")
        #expect(try #require(browsing.journal.entries(since: .distantPast).last).address == "example.com/new?…")
        #expect(throws: SourceError.self) { try save("https://example.com/new?" + String(repeating: "a", count: 400)) }
    }

    @Test func aSaveWithAnUnknownEndIsNotRepeated() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.saveSecret(page, clicks: ["Create"], prefix: "sk-", item: ItemQuery(item: "Shop"), field: "token")).id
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
        #expect(browsing.secret(task, "username") == "absent")
        #expect(browsing.secret(task, "password") == "value", "the site may ask again who is there")
        #expect(browsing.secret(task, "password") == "absent")
        #expect(setup("https://evil.net", ["JBSWY3DPEHPK3PXP"]) == false)
        #expect(setup("https://example.com", ["JBSWY3DPEHPK3PXP", "MFRGGZDFMZTWQ2LK"]) == false)
        #expect(setup("https://example.com", ["otpauth://totp/Shop?secret=JBSWY3DPEHPK3PXP", "jbsw y3dp ehpk 3pxp"]) == true)
        #expect(browsing.secret(task, "password") == "absent")
        #expect(browsing.secret(task, "otp") == "value")
        #expect(browsing.secret(task, "otp") == "absent")
        #expect(try browsing.finish(task, ["status": "two_factor_on", "recovery_codes": "not_found"])["status"] == "two_factor_on")
        #expect(browsing.source.saved == ["code", "code confirmed"])
    }

    @Test func aSavedTwoFactorSecretEndsTheUseOfThePassword() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.enableTwoFactor(page, account: nil, clicks: [], finishClicks: [])).id
        #expect(browsing.report("twoFactorSetup", task, ["origin": "https://example.com", "candidates": ["JBSWY3DPEHPK3PXP"]])?["ok"] == true)
        #expect(browsing.secret(task, "password") == "absent", "it could turn the protection off again")
        #expect(try browsing.finish(task, ["status": "two_factor_on", "recovery_codes": "saved", "codes_file": "left"])["codes_file"] == "left")
    }

    @Test func oneApprovalConfirmsOneThing() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.confirmIdentity(page, account: nil)).id
        #expect(browsing.link.first { $0["type"] == "start" }?["mode"] == "confirm")
        #expect(browsing.asked.first?.kind == .confirmIdentity && browsing.asked.first?.address == "example.com/login")
        #expect(browsing.secret(task, "username") == "absent")
        #expect(browsing.secret(task, "otp", to: "https://evil.net") == "site_mismatch")
        #expect(browsing.secret(task, "otp") == "value")
        #expect(browsing.secret(task, "otp") == "absent")
        #expect(browsing.secret(task, "password") == "value")
        #expect(browsing.secret(task, "password") == "absent")
        #expect(try browsing.finish(task, ["status": "nothing_to_confirm"]) == ["status": "nothing_to_confirm"])
    }

    @Test func recoveryCodesMayNeedThePasswordOnce() throws {
        let browsing = try Browsing(.chosen("shop"))
        let task = try browsing.start(.saveRecoveryCodes(page, account: nil, clicks: [])).id
        #expect(browsing.secret(task, "password", from: "https://evil.net") == "site_mismatch")
        #expect(browsing.secret(task, "password") == "value")
        #expect(browsing.secret(task, "password") == "absent")
        #expect(browsing.secret(task, "otp") == "absent")
    }

    @Test(arguments: [("me@example.com", 1, true), ("somebody", 2, false), ("anna", 1, false)], [true, false])
    func aCodeOfAnotherAccountIsNotSaved(_ expected: (named: String, questions: Int, isSaved: Bool), hasSite: Bool) throws {
        let browsing = try Browsing(.chosen("shop"), .denied)
        let (named, questions, isSaved) = expected
        browsing.source.titles["anna"] = "Shop anna"
        browsing.source.usernames["anna"] = "anna"
        let task = try browsing.start(.enableTwoFactor(page, account: "me@example.com", clicks: [], finishClicks: [])).id
        #expect(browsing.asked[0].details == [.alsoSaves("recovery codes"), .passwordIfAsked])
        let label = hasSite ? "Shop:\(named)" : named
        let verdict = browsing.report("twoFactorSetup", task, ["origin": "https://example.com", "candidates": [.string("otpauth://totp/\(label)?secret=JBSWY3DPEHPK3PXP&issuer=Shop")]])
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

@Suite struct BrowserPorts {
    @Test(arguments: ["--user-data-dir=/x", "-user-data-dir=/x", "--log-net-log=/x", "--host-resolver-rules=MAP * 127.0.0.1", "--ignore-certificate-errors", "--proxy-server=x", "-remote-debugging-port=1", "--"])
    func aSwitchThatChromeDoesNotGiveItselfIsRefused(_ argument: String) {
        #expect(Browser.suspiciousSwitch(in: ["--restart", argument]) == argument)
    }

    @Test func anOrdinaryStartIsFine() {
        #expect(Browser.suspiciousSwitch(in: ["--origin-trial-disabled-features=A|B", "--restart", "--restart", "--flag-switches-begin", "--enable-features=X", "--flag-switches-end", "-psn_0_1", "https://example.com/--x"]) == nil)
    }

    /// The number of a closed connection goes to the next file.
    @Test func aLateAnswerReachesNoOtherFile() throws {
        final class Slow: Approver {
            let asked = DispatchSemaphore(value: 0), answer = DispatchSemaphore(value: 0)
            func ask(_ question: Question, until deadline: Date, cancelled: @escaping () -> Bool) -> Answer { .none }
            func choose(_ question: SiteQuestion, until deadline: Date, cancelled: @escaping () -> Bool) -> SiteAnswer {
                guard question.kind == .pickKey else { return .chosen("shop") }
                asked.signal()
                answer.wait()
                return .denied
            }
        }
        let folder = "/tmp/kcp\(getpid())"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let person = Slow()
        let sites = Sites(source: FakeLogins(), gate: Gate(approver: person), journal: try Journal(folder: folder + "/journal"), vaultMemory: .init(load: { nil }, save: { _ in }), limits: .init(patience: 0.2, connecting: 5), wakeBrowser: {})
        let port = BrowserPort(sites: sites, socket: folder + "/s", extensionVersion: nil) { _, _ in nil }
        Thread.detachNewThread { try? port.listen() }
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        // A connection the app gave up on must fail the test, not end all of them.
        _ = fcntl(client, F_SETNOSIGPIPE, 1)
        let end = Date() + 10
        while Wire.withAddress(folder + "/s", { connect(client, $0, $1) }) != 0 {
            try #require(Date() < end, "the app did not start listening")
            usleep(20_000)
        }
        Wire.setTimeout(client, seconds: 20)
        try Wire.send(["type": "hello", "protocol": 1] as JSON, to: client)
        _ = try Wire.receive(JSON.self, from: client)
        guard case .task(let id, _) = try sites.answer(.saveSecret(page, clicks: ["Create"], prefix: nil, item: ItemQuery(item: "Shop"), field: "t"), caller) else { return }
        _ = try Wire.receive(JSON.self, from: client)
        try Wire.send(["type": "captured", "requestId": "r1", "taskId": .string(id), "origin": "https://example.com", "values": [key], "confirm": true] as JSON, to: client)
        #expect(person.asked.wait(timeout: .now() + 10) == .success)
        close(client)
        for _ in 0..<200 where sites.isConnected { usleep(20_000) }
        usleep(200_000)
        let files = (0..<40).map { open("\(folder)/other\($0)", O_RDWR | O_CREAT, 0o600) }
        person.answer.signal()
        usleep(500_000)
        #expect((0..<40).allSatisfy { FileManager.default.contents(atPath: "\(folder)/other\($0)") == Data() })
        files.forEach { close($0) }
    }
}
