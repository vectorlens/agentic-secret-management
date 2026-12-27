import Foundation
import Shared
import Testing

@testable import Broker

private struct FakeReviewer: Reviewer {
    var answer: Review?
    func review(_ request: ReviewRequest, cancelled: () -> Bool) -> Review? { answer }
}

/// Stands in for Claude Code: keeps what it was given and runs `script`.
private func haiku(_ script: String, isOn: Bool = true, patience: TimeInterval = 20) throws -> (reviewer: ModelReviewer, folder: String) {
    let folder = NSTemporaryDirectory() + "review-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let program = folder + "/claude"
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > arguments\ncat > input\n\(script)\n".write(toFile: program, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program)
    var model = CheckingModel.haiku(program: { program })
    model.patience = patience
    return (ModelReviewer(isOn: { isOn }, models: [caller.agent: model], folder: folder, language: "en"), folder)
}

@Suite struct Reviews {
    @Test func thePersonSeesTheWarningAndStillDecides() throws {
        let person = FakePerson(.allowed(.items, .once))
        var warnings = 0
        let agreement = try Gate(approver: person, reviewer: FakeReviewer(answer: .doubt("odd"))).check(question(first), cancelled: { false }, warned: { warnings += 1 })
        #expect(agreement != nil)
        #expect(person.asked[0].review == .doubt("odd"))
        #expect(warnings == 1)
    }

    @Test(arguments: [nil, .fits, .unavailable] as [Review?]) func nothingElseCountsAsAWarning(_ review: Review?) throws {
        let person = FakePerson(.allowed(.items, .once))
        _ = try Gate(approver: person, reviewer: FakeReviewer(answer: review)).check(question(first), cancelled: { false }, warned: { Issue.record("warned") })
        #expect(person.asked[0].review == review)
    }

    @Test func theRequestGoesInWithoutShowingInTheArguments() throws {
        var asking = caller
        (asking.task, asking.step) = ("fix the button", "Run the tests")
        let (reviewer, folder) = try haiku(#"echo '{"result":"```json\\n{\\"warn\\": true, \\"why\\": \\"Not needed\\"}\\n```"}'"#)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        #expect(reviewer.review(ReviewRequest(question(first, from: asking)), cancelled: { false }) == .doubt("Not needed"))
        let input = try String(contentsOfFile: folder + "/input", encoding: .utf8)
        for word in ["fix the button", "Run the tests", "Stripe key", "Development"] { #expect(input.contains(word)) }
        #expect(try !String(contentsOfFile: folder + "/arguments", encoding: .utf8).contains("fix the button"))
    }

    @Test func aBrokenSlowOrMissingReviewerIsSaid() throws {
        let request = ReviewRequest(question(first))
        for script in ["exit 1", "echo nonsense", #"echo '{"result":"I cannot"}'"#] {
            let (reviewer, folder) = try haiku(script)
            #expect(reviewer.review(request, cancelled: { false }) == .unavailable)
            try? FileManager.default.removeItem(atPath: folder)
        }
        let (slow, folder) = try haiku("exec sleep 60", patience: 0.5)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let started = Date()
        #expect(slow.review(request, cancelled: { false }) == .unavailable)
        #expect(Date().timeIntervalSince(started) < 20)
        for models in [[:], [caller.agent: CheckingModel.haiku(program: { nil })], ["Another agent": .haiku(program: { "/usr/bin/true" })]] {
            #expect(ModelReviewer(isOn: { true }, models: models, folder: "/", language: "en").review(request, cancelled: { false }) == .unavailable)
        }
    }

    @Test func readsWhatCodexPrints() {
        let output = """
            {"type":"thread.started","thread_id":"1"}
            {"type":"item.completed","item":{"type":"reasoning","text":"{}"}}
            {"type":"item.completed","item":{"type":"agent_message","text":"{\\"warn\\":true,\\"why\\":\\"Odd\\"}"}}
            {"type":"turn.completed","usage":{}}
            """
        let answer = CheckingModel.luna(program: { nil }, home: "/nowhere").answer(Data(output.utf8))
        #expect(answer.map(ModelReviewer.read) == .doubt("Odd"))
    }

    @Test func takesTheNewestLunaCodexOffers() throws {
        let home = NSTemporaryDirectory() + "luna-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: home) }
        #expect(CheckingModel.newestLuna(home: home) == ("gpt-6-luna", "GPT-6-Luna"))
        try FileManager.default.createDirectory(atPath: home + "/.codex", withIntermediateDirectories: true)
        try #"{"models":[{"slug":"gpt-8-luna","visibility":"hide"},{"slug":"gpt-7-sol","visibility":"list"},{"slug":"gpt-7-luna","display_name":"GPT-7-Luna","visibility":"list"},{"slug":"gpt-6-luna","visibility":"list"}]}"#
            .write(toFile: home + "/.codex/models_cache.json", atomically: true, encoding: .utf8)
        #expect(CheckingModel.newestLuna(home: home) == ("gpt-7-luna", "GPT-7-Luna"))
    }

    @Test func nothingRunsWhenItIsOff() throws {
        let (reviewer, folder) = try haiku("", isOn: false)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        #expect(reviewer.review(ReviewRequest(question(first)), cancelled: { false }) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder + "/input"))
    }

    @Test func aWebsiteRequestLeavesOutTheAddressTheAccountAndParts() throws {
        func ask(_ kind: SiteQuestion.Kind, _ details: [SiteQuestion.Detail] = []) -> ReviewRequest? {
            ReviewRequest(SiteQuestion(
                kind: kind, caller: caller, address: "shop.example.com/reset/t0ken", reason: "Check orders", details: details,
                choices: [.init(id: "1", label: "Shop (anna@example.com)", vault: "Work")], suggested: nil))
        }
        let request = try #require(ask(.saveSecret, [.username("anna@example.com"), .clicks(["Create"])]))
        let sent = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        #expect(request.website == "shop.example.com" && request.buttons == ["Create"])
        #expect(!sent.contains("t0ken") && !sent.contains("anna"))
        #expect(ask(.pickKey) == nil)
        #expect(ask(.enableTwoFactor, [.otherAccount("x")]) == nil)
    }
}
