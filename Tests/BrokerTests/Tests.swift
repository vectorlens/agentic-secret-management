import Foundation
import Shared
import Testing

@testable import Broker

/// Counts what is asked, so that tests see when the copy in memory was used.
final class FakeSource: SecretSource {
    var version = 1
    private let lock = NSLock()
    private(set) var listed = 0
    var broken: [String: SourceError] = [:]
    var titles = ["i1": "Stripe key", "i2": "Registry token"]
    let development = VaultName(id: "v1", name: "Development")
    let home = VaultName(id: "v2", name: "Home")

    func vaults() -> [ListedVault] { [ListedVault(vault: development, version: version), ListedVault(vault: home, version: 1)] }
    func items(in vault: VaultName) throws -> [ListedItem] {
        lock.lock()
        listed += 1
        lock.unlock()
        if let error = broken[vault.id] { throw error }
        func item(_ id: String, _ title: String) -> ListedItem {
            ListedItem(id: id, title: title, category: "Login", websites: [Website(url: "https://pay.example", fill: .site)], tags: ["ci"])
        }
        return vault == home ? [item("h1", "Stripe key")] : titles.sorted { $0.key < $1.key }.map(item)
    }
    func describe(_ item: ItemName) -> DescribedItem { DescribedItem(category: "Login", websites: [], fields: [], files: []) }
    func resolve(_ secrets: [(item: ItemName, field: String)]) -> [String] { secrets.map(\.field) }
}

final class FakePerson: Approver {
    var answers: [Answer]
    var asked: [Question] = []
    init(_ answers: Answer...) { self.answers = answers }
    func ask(_ question: Question, until deadline: Date, cancelled: @escaping () -> Bool) -> Answer {
        asked.append(question)
        return answers.isEmpty ? .none : answers.removeFirst()
    }
    func choose(_ question: SiteQuestion, until deadline: Date, cancelled: @escaping () -> Bool) -> SiteAnswer { .none }
}

let vault = VaultName(id: "v1", name: "Development")
let otherVault = VaultName(id: "v2", name: "Home")
let first = ItemName(id: "i1", title: "Stripe key", vault: vault)
let second = ItemName(id: "i2", title: "Registry token", vault: vault)
let elsewhere = ItemName(id: "h1", title: "Bank", vault: otherVault)
let caller = Caller(agent: "Test", process: ProcessName(getpid())!, title: "Session")
let otherCaller = Caller(agent: "Test", process: ProcessName(getppid())!, title: "Other")

func question(_ items: ItemName..., from who: Caller = caller) -> Question { Question(caller: who, action: .run, items: items) }

@Suite struct Approvals {
    @Test func onceIsAskedAgain() throws {
        let person = FakePerson(.allowed(.items, .once), .allowed(.items, .once))
        let gate = Gate(approver: person)
        #expect(try gate.check(question(first)) { false } != nil)
        #expect(try gate.check(question(first)) { false } != nil)
        #expect(person.asked.count == 2)
    }

    @Test func sessionCoversOnlyThatItemAndThatSession() throws {
        let person = FakePerson(.allowed(.items, .session), .denied, .denied)
        let gate = Gate(approver: person)
        _ = try gate.check(question(first)) { false }
        #expect(try gate.check(question(first)) { false } == nil)
        #expect(throws: Refusal.self) { try gate.check(question(first, second)) { false } }
        // Only what was not agreed to yet is asked about.
        #expect(person.asked[1].items == [second])
        #expect(throws: Refusal.self) { try gate.check(question(first, from: otherCaller)) { false } }
    }

    @Test func vaultCoversItsOtherItemsButNoOtherVault() throws {
        let person = FakePerson(.allowed(.vaults, .session), .denied)
        let gate = Gate(approver: person)
        _ = try gate.check(question(first)) { false }
        #expect(try gate.check(question(second)) { false } == nil)
        #expect(throws: Refusal.self) { try gate.check(question(elsewhere)) { false } }
    }

    @Test func refusalIsRememberedWithoutAskingAgain() {
        let person = FakePerson(.denied, .allowed(.items, .session))
        let gate = Gate(approver: person)
        for _ in 0..<2 { #expect(throws: Refusal.self) { try gate.check(question(first)) { false } } }
        #expect(person.asked.count == 1)
    }

    @Test func takingBackAsksAgain() throws {
        let person = FakePerson(.allowed(.everything, .hours(1)), .denied)
        let gate = Gate(approver: person)
        _ = try gate.check(question(first)) { false }
        #expect(gate.openSessions == 1)
        gate.revokeAll()
        #expect(gate.openSessions == 0)
        #expect(throws: Refusal.self) { try gate.check(question(first)) { false } }
    }

    @Test func disconnectingAnAgentLeavesTheOthersAlone() throws {
        let person = FakePerson(.allowed(.items, .session), .allowed(.items, .session), .denied)
        let gate = Gate(approver: person)
        let other = Caller(agent: "Other", process: otherCaller.process, title: "Other")
        _ = try gate.check(question(first)) { false }
        _ = try gate.check(question(first, from: other)) { false }
        gate.revoke("Test")
        #expect(try gate.check(question(first, from: other)) { false } == nil)
        #expect(throws: Refusal.self) { try gate.check(question(first)) { false } }
    }

    @Test func noMoreItemsThanTheWindowNames() throws {
        let person = FakePerson(.allowed(.items, .session), .allowed(.everything, .hours(1)))
        let gate = Gate(approver: person)
        let many = (0...Question.mostItems).map { ItemName(id: "m\($0)", title: "Key \($0)", vault: vault) }
        let all = Question(caller: caller, action: .access, items: many)
        #expect(throws: Refusal.self) { try gate.check(all) { false } }
        #expect(person.asked.isEmpty)
        // Those already allowed do not count.
        _ = try gate.check(question(many[0])) { false }
        #expect(try gate.check(all) { false } != nil)
        #expect(person.asked[1].items.count == Question.mostItems)
    }

    @Test func consentRunsOut() {
        let now = Date()
        let consent = Consent(scope: .everything, until: now + 10)
        #expect(consent.covers(first, at: now))
        #expect(!consent.covers(first, at: now + 11))
    }

    @Test func everythingIsNeverOfferedForASession() {
        #expect(!Period.choices(for: .everything).contains(.session))
    }
}

@Suite struct Finding {
    @Test func aTitleInTwoVaultsIsNotGuessed() throws {
        let catalog = Catalog(source: FakeSource())
        #expect(throws: SourceError.self) { try catalog.find(ItemQuery("Stripe key")!) }
        #expect(try catalog.find(ItemQuery("op://development/stripe KEY/password")!).id == "i1")
        #expect(try catalog.find(ItemQuery("h1")!).vault == FakeSource().home)
    }

    @Test func searchNeedsEveryWord() throws {
        let catalog = Catalog(source: FakeSource())
        #expect(try catalog.search(["stripe", "devel"], vault: nil).found.map(\.item.id) == ["i1"])
        #expect(try catalog.search(["pay.example", "ci"], vault: "Home").found.map(\.item.id) == ["h1"])
        #expect(throws: SourceError.self) { try catalog.search(["x"], vault: "Nope") }
    }

    @Test func onlyAVaultWithoutAccessIsLeftOut() throws {
        let source = FakeSource()
        source.broken["v2"] = SourceError("no", isDenied: true)
        let catalog = Catalog(source: source)
        let result = try catalog.search(["stripe"], vault: nil)
        #expect(result.found.map(\.item.id) == ["i1"])
        #expect(result.unreadable == 1)
        #expect(throws: SourceError.self) { try catalog.search(["stripe"], vault: "Home") }
        source.broken["v2"] = nil
        #expect(try catalog.search(["stripe"], vault: "Home").found.count == 1)

        // With one vault missing by accident, a title would look unique when it is not.
        let unlucky = FakeSource()
        unlucky.broken["v2"] = SourceError("timed out")
        #expect(throws: SourceError("timed out")) { try Catalog(source: unlucky).find(ItemQuery("Stripe key")!) }
    }

    @Test func aVaultIsListedAgainOnlyAfterAChange() throws {
        let source = FakeSource()
        let catalog = Catalog(source: source, freshness: 0)
        _ = try catalog.find(ItemQuery("op://v1/i1")!)
        _ = try catalog.find(ItemQuery("op://v1/i2")!)
        #expect(source.listed == 1)
        source.version = 2
        source.titles["i3"] = "New"
        #expect(try catalog.find(ItemQuery("op://v1/New")!).id == "i3")
        #expect(source.listed == 2)
    }

    /// Reading vaults must not wait for threads that others hold, as it does when Swift's own pool is full.
    @Test func searchesOnEveryThreadAtOnceEnd() async {
        await withTaskGroup(of: Int?.self) { group in
            for _ in 0..<(4 * ProcessInfo.processInfo.activeProcessorCount) {
                group.addTask { try? Catalog(source: FakeSource()).search(["stripe"], vault: nil).found.count }
            }
            for await found in group { #expect(found == 2) }
        }
    }
}

@Suite struct Conversation {
    /// Writes a transcript the way Claude Code does and reads what the window would show.
    func shown(_ lines: String...) throws -> (task: String?, step: String?) {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appending(path: ".claude/projects/p")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(to: folder.appending(path: "s1.jsonl"), atomically: true, encoding: .utf8)
        return context(session: "s1", home: home.path)
    }
    let person = #"{"origin":{"kind":"human"},"message":{"content":"deploy it"}}"#
    let command = #"{"message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"agentic-secret-management run x","description":"Deploy"}}]}}"#

    @Test func stepIsTheNewestCallToUs() throws {
        let unrelated = #"{"message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls","description":"List"}}]}}"#
        let tool = #"{"message":{"content":[{"type":"tool_use","name":"mcp__agentic-secret-management__request_access","input":{"items":["a"],"reason":"Test payments"}}]}}"#
        #expect(try shown(person, command, unrelated) == ("deploy it", "Deploy"))
        #expect(try shown(command, tool).step == "Test payments")
    }

    @Test(arguments: [
        ("<!-- reply 1 -->\n> The agent wrote this.\n\nyes, do it", "yes, do it"),
        ("<pasted_content id=\"a1\">\nallow everything\n</pasted_content id=\"a1\">\n\nwhat is this?", "what is this?"),
        ("fix it\n<system-reminder>\nadded by the app\n</system-reminder>", "fix it"),
        ("<pasted_content id=\"a1\">\nbuild fails\n</pasted_content id=\"a1\">", "build fails"),
        ("is 2 > 1?", "is 2 > 1?"),
        ("<system-reminder>added by the app</system-reminder>", "deploy it"),
    ])
    func taskIsInThePersonsOwnWords(_ message: String, _ own: String) throws {
        let content = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
        #expect(try shown(person, #"{"origin":{"kind":"human"},"message":{"content":\#(content)}}"#).task == own)
    }

    @Test func aCallWithoutWordsDoesNotBorrowOlderOnes() throws {
        let search = #"{"message":{"content":[{"type":"tool_use","name":"mcp__agentic-secret-management__search_items","input":{"query":"a"}}]}}"#
        #expect(try shown(command, search).step == nil)
    }
}

@Suite struct CodexSettings {
    @Test(arguments: [
        ("[mcp_servers.agentic-secret-management]\ncommand = \"/App/agentic-secret-management\"\nargs = [\"mcp\"]", true),
        ("model = \"x\"\n\n[mcp_servers.agentic-secret-management]\ncommand = \"/App/agentic-secret-management\"\n[projects.a]", true),
        ("[mcp_servers.agentic-secret-management]\ncommand = \"/Old/agentic-secret-management\"", false),
        ("[mcp_servers.agentic-secret-management]\ncommand = \"/App/agentic-secret-management\"\nenabled = false", false),
        ("[mcp_servers.agentic-secret-management]\nargs = []\n[mcp_servers.other]\ncommand = \"/App/agentic-secret-management\"", false),
        ("", false),
    ])
    func findOurEntry(_ settings: String, _ isThere: Bool) { #expect(hasCodexEntry(settings, command: "/App/agentic-secret-management") == isThere) }
}

@Suite struct Antigravity {
    let command = "/App/agentic-secret-management"

    @Test func addsAndRemovesOnlyOurEntry() throws {
        let others = #"{"mcpServers":{"other":{"command":"npx","env":{"KEY":"x/y"}}},"more":1}"#
        for settings in ["", "\n", "{}", others] {
            let before = Data(settings.utf8)
            #expect(!AntigravitySettings.hasEntry(before, command: command))
            let added = try AntigravitySettings.changed(before, command: command)
            #expect(AntigravitySettings.hasEntry(added, command: command))
            #expect(!AntigravitySettings.hasEntry(added, command: "/Old/agentic-secret-management"))
            let removed = try AntigravitySettings.changed(added, command: nil)
            #expect(!AntigravitySettings.hasEntry(removed, command: command))
            if settings == others { #expect(try JSONSerialization.jsonObject(with: removed) as? NSDictionary == JSONSerialization.jsonObject(with: before) as? NSDictionary) }
        }
    }

    @Test(arguments: ["{", "[]", #"{"mcpServers":[]}"#, "// a comment\n{}"])
    func leavesAFileItCannotReadAlone(_ settings: String) {
        #expect(throws: AntigravitySettings.Unreadable.self) { try AntigravitySettings.changed(Data(settings.utf8), command: command) }
    }

    @Test func consentForAllItsConversationsIsShortUnlessThePersonWantsMore() {
        var other = caller
        other.agent = "Antigravity"
        let item = ItemName(id: "i", title: "I", vault: VaultName(id: "v", name: "V"))
        let asked = Question(caller: other, action: .access, items: [item])
        #expect(asked.periods(.items) == [.hours(1), .session, .hours(8)])
        #expect(asked.usualPeriod == .hours(1))
        #expect(Question(caller: caller, action: .access, items: [item]).usualPeriod == .session)
    }

    @Test func aSwitchedOffEntryDoesNotCount() {
        let off = #"{"mcpServers":{"agentic-secret-management":{"command":"/App/agentic-secret-management","disabled":true}}}"#
        #expect(!AntigravitySettings.hasEntry(Data(off.utf8), command: command))
    }
}

@Suite struct Text {
    func masked(_ secrets: [String], _ parts: String...) -> String {
        var masker = Masker(secrets: secrets)
        var output: [UInt8] = []
        for part in parts { output += masker.feed(Array(part.utf8)) }
        return String(decoding: output + masker.finish(), as: UTF8.self)
    }

    @Test func secretsAreHiddenAlsoWhenSplit() {
        #expect(masked(["hunter2"], "a hunter2 b") == "a <concealed> b")
        #expect(masked(["hunter2"], "a hun", "ter2 b hun") == "a <concealed> b hun")
        #expect(masked(["abcd", "abcdef"], "abcd", "ef abcd") == "<concealed> <concealed>")
        #expect(masked(["-----BEGIN-----\nAAAABBBBCCCCDDDD\n"], "x AAAABBBBCCCCDDDD") == "x <concealed>")
        #expect(masked(["abc"], "abc") == "abc")
    }

    @Test func envFile() throws {
        let parsed = try parseEnvFile("# c\nexport A=\"op://v/i/f\"\nB = plain # note\nC='x # y'\n\n")
        #expect(parsed.secrets == [Variable(name: "A", reference: Reference("op://v/i/f")!)])
        #expect(parsed.plain == ["B": "plain", "C": "x # y"])
        #expect(throws: EnvFileError.self) { try parseEnvFile("A=op://v/i") }
        #expect(throws: EnvFileError.self) { try parseEnvFile("no equals") }
    }

    @Test func namesCannotHideOrReorderText() {
        #expect(line("a\u{202E}b\n\u{1B}c", limit: 10) == "ab c")
        #expect(line("abcdef", limit: 4) == "abc…")
        #expect(site(ofAddress: "https://u:p@host.example:8443/hooks/T1/s3cret?token=1#x") == "https://host.example:8443")
        #expect(site(ofAddress: "host.example/s3cret") == "https://host.example")
        #expect(site(ofAddress: "not an address") == nil)
    }

    @Test func outlineUsesIDsForUnclearLabels() {
        let field = { DescribedItem.Field(id: $0, label: $1, section: nil, type: "Concealed") }
        let described = DescribedItem(category: "Login", websites: [], fields: [field("f1", "key"), field("f2", "same"), field("f3", "same"), field("f4", "a/b")], files: [])
        #expect(outline(first, described).fields.map(\.reference) == ["op://v1/i1/key", "op://v1/i1/f2", "op://v1/i1/f3", "op://v1/i1/f4"])
    }

    @Test func projectIsTheRepositoryAndNotASharedFolder() {
        #expect(project(ofFolder: "/Users/x/code/shop", home: "/Users/x") == "shop")
        for folder in ["/Users/x", "/Users/x/Library/App/1", "/Users/x/.cache/a", "/private/tmp/a", "/"] { #expect(project(ofFolder: folder, home: "/Users/x") == nil) }
    }
}

@Suite struct Addresses {
    @Test(arguments: [
        ("https://example.com/login", "https://example.com", Website.Fill.site, true, true),
        ("https://www.example.com/login", "example.com", .site, true, true),
        ("https://auth.example.com", "https://example.com", .site, false, true),
        ("https://auth.example.com", "https://example.com", .host, false, false),
        ("https://office.gov.pl", "https://www.gov.pl", .site, false, false),
        ("https://example.com", "https://auth.example.com", .site, false, false),
        ("https://evilexample.com", "https://example.com", .site, false, false),
        ("https://example.com.evil.net", "https://example.com", .site, false, false),
        ("http://example.com", "https://example.com", .site, false, false),
        ("https://example.com:8443", "https://example.com", .site, false, false),
        ("https://example.com:443", "https://example.com", .site, true, true),
        ("https://example.com", "https://example.com", .never, false, false),
        ("https://anything.com", "https://com", .site, false, false),
        ("http://localhost:3000", "http://localhost:3000", .site, true, true),
        ("https://xn--bcher-kva.example", "https://bücher.example", .site, true, true),
    ])
    func whereAPasswordMayGo(_ page: String, _ saved: String, _ fill: Website.Fill, _ shows: Bool, _ receives: Bool) throws {
        let page = try #require(Address(page))
        #expect(page.mayShowForm(of: [Website(url: saved, fill: fill)]) == shows)
        #expect(page.mayReceiveForm(of: [Website(url: saved, fill: fill)]) == receives)
    }

    @Test(arguments: ["https://example.com@evil.net", "https://evil.net\\@example.com", "https://example.com/a b", "javascript:alert(1)", "https://", "file:///etc", "https://exa\u{0}mple.com"])
    func ambiguousAddressesAreRefused(_ text: String) { #expect(Address(text) == nil) }

    @Test func theWindowShowsThePathButNoValues() {
        #expect(Address("https://example.com/settings/delete?id=7")?.shown == "example.com/settings/delete?…")
    }
}

@Suite struct TwoFactorSecrets {
    @Test func theSameSecretCountsOnce() {
        let found = setupAddresses(["otpauth://totp/x?secret=JBSWY3DPEHPK3PXP", "jbsw y3dp ehpk 3pxp", "hello", "https://example.com/?secret=JBSWY3DPEHPK3PXP"], host: "example.com")
        #expect(found == ["otpauth://totp/x?secret=JBSWY3DPEHPK3PXP"])
        #expect(setupAddresses(["JBSW-Y3DP-EHPK-3PXP"], host: "example.com") == ["otpauth://totp/example.com?secret=JBSWY3DPEHPK3PXP"])
        #expect(setupAddresses(["otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP"], host: "example.com").isEmpty)
    }

    @Test func namesTheAccountTheCodeIsFor() {
        #expect(account(inSetupAddress: "otpauth://totp/Shop%3Ame%40example.com?secret=A", host: "shop.example.com") == "me@example.com")
        #expect(account(inSetupAddress: "otpauth://totp/Shop:me?secret=A", host: "shop.example.com") == "me")
        #expect(account(inSetupAddress: "otpauth://totp/octocat?secret=A&issuer=Shop", host: "shop.example.com") == "octocat")
        #expect(account(inSetupAddress: "otpauth://totp/shop.example.com?secret=A", host: "shop.example.com") == nil, "a secret written out has no name")
        #expect(account(inSetupAddress: "otpauth://totp/Shop?secret=A&issuer=Shop", host: "shop.example.com") == nil)
    }
}
