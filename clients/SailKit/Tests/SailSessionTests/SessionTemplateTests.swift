import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let environed = "00000000-0000-7000-8000-000000000038"
private let path = "/v1/channels/\(environed)/environment"
private let builds = ChannelEnvironment.May(change: true, setUp: false, template: true)

/// Each verb the app asks of a template, the action its route names, and the body it sends.
private let asks: [(TemplateAsk, String, String?)] = [
    (.build, "build", nil), (.edit, "edit", nil), (.save(note: "Added the linters."), "save", #"{"note":"Added the linters."}"#), (.discard, "discard", nil),
    (.takeOver(from: "fde_00000000000000000000000000000003"), "take-over", #"{"from":"fde_00000000000000000000000000000003"}"#),
]

/// The recorded frame's Environment, its template as `change` leaves it.
private func template(_ frame: inout [String: Any], _ change: (inout [String: Any]) -> Void) {
    var object = frame["object"] as? [String: Any] ?? [:]
    var template = object["template"] as? [String: Any] ?? [:]
    change(&template)
    object["template"] = template
    frame["object"] = object
}

/// A channel's template from the channel (WIRE.md section 4l): each verb is sent once, its answer placed where the Environment is
/// held as a change's is, and said as taken, refused in the server's words or not confirmed; the held Environment stays true by
/// events, which never say why a verb failed, so one that tells a failure it does not hold, or holds without why, is read again by
/// who builds and edits.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionTemplateTests {
    /// The store launched with the Environment open, read at `seq` by one who may do `may`.
    private func opened(seq: Int = 12, may: ChannelEnvironment.May = builds) async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(environment: environed)
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: seq) { body in
            body["may"] = ["change": may.change, "set_up": may.setUp, "template": may.template]
        })
        await bench.until { bench.store.environment?.isRead == true }
        return (bench, stream)
    }

    private func held(_ bench: Bench) -> ChannelEnvironment? {
        bench.store.environment?.environment
    }

    /// An event tells that a verb failed, never why, which is its reader's own: one who builds and edits has the Environment read
    /// again for it, once for each failure. The same failure told again keeps the reason read and asks nothing; another failure is
    /// read again; one who does not build and edit asks nothing.
    @Test func anEventThatTellsAFailureItDoesNotHoldReadsWhyAgainForWhoBuildsAndEdits() async throws {
        let (bench, stream) = try await opened()
        let why = "The template's disk is full."
        let frame = try #require(try Goldens.object("wire/stream-environment-changed-save-failed.json")["data"] as? [String: Any])
        var failing = try #require((frame["object"] as? [String: Any])?["template"] as? [String: Any])
        failing["failed"] = try #require(failing["failed"] as? [String: Any]).merging(["reason": why]) { $1 }
        stream.write(try Wire.frame("environment-changed-save-failed", id: 13))
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: 13) { body in
            (body["template"], body["may"]) = (failing, ["change": true, "set_up": false, "template": true])
        })
        await bench.until { held(bench)?.template?.failed?.reason == why }
        #expect(held(bench)?.template?.failed?.verb == .known(.save) && held(bench)?.template?.editing?.phase == .known(.open))
        stream.write(try Wire.frame("environment-changed-save-failed", id: 14) { $0["object"] = ($0["object"] as? [String: Any])?.merging(["tag": "later"]) { $1 } })
        await bench.until { held(bench)?.tag == "later" }
        #expect(held(bench)?.template?.failed?.reason == why && held(bench)?.may == builds && bench.store.reading == 0, "the same failure is not read again")
        stream.write(try Wire.frame("environment-changed-save-failed", id: 15) { frame in
            template(&frame) { $0["failed"] = ["verb": "discard", "by": "fde_00000000000000000000000000000003", "at": "2026-11-11T09:05:00.000Z"] }
        })
        try await bench.asked("GET \(path)").reply(.failure(.unreachable("gone")))
        await bench.until { held(bench)?.template?.failed?.verb == .known(.discard) && bench.store.reading == 0 }
        #expect(held(bench)?.template?.failed?.reason == nil && bench.store.failed.isEmpty, "another failure's reason is not this one's, and its read's failure is unsaid")

        let (member, others) = try await opened(may: .init(change: true, setUp: false))
        others.write(try Wire.frame("environment-changed-save-failed", id: 13))
        await member.until { held(member)?.template?.failed != nil }
        #expect(held(member)?.template?.failed?.reason == nil && member.store.reading == 0, "who does not build and edit is told no reason, so asks none")
    }

    /// A read again for why that fails leaves the failure held without it, and asks nothing more by itself: the next event that tells
    /// the same failure has it read again, once; with why held, the same failure told again asks nothing; and one who does not
    /// build and edit, told the same failure twice, asks nothing.
    @Test func aFailureHeldWithoutWhyIsReadAgainByTheNextEventThatTellsItUntilWhyIsHeld() async throws {
        let (bench, stream) = try await opened()
        let why = "The template's disk is full."
        let frame = try #require(try Goldens.object("wire/stream-environment-changed-save-failed.json")["data"] as? [String: Any])
        var failing = try #require((frame["object"] as? [String: Any])?["template"] as? [String: Any])
        failing["failed"] = try #require(failing["failed"] as? [String: Any]).merging(["reason": why]) { $1 }
        let tagged = { (tag: String) in { (frame: inout [String: Any]) in frame["object"] = (frame["object"] as? [String: Any])?.merging(["tag": tag]) { $1 } } }
        let read = "GET \(path)"
        stream.write(try Wire.frame("environment-changed-save-failed", id: 13))
        try await bench.asked(read).reply(.failure(.unreachable("gone")))
        await bench.until { held(bench)?.template?.failed != nil && bench.store.reading == 0 }
        #expect(held(bench)?.template?.failed?.reason == nil && bench.store.failed.isEmpty && bench.gets.count(where: { $0 == read }) == 2, "a read that failed is not asked again by itself")
        stream.write(try Wire.frame("environment-changed-save-failed", id: 14, tagged("second")))
        let again = try await bench.asked(read)
        #expect(held(bench)?.tag == "second" && bench.store.reading == 1 && bench.gets.count(where: { $0 == read }) == 3, "the same failure, held without why, is read again once")
        again.answer(try Wire.answer("environment", seq: 14) { body in
            (body["template"], body["may"]) = (failing, ["change": true, "set_up": false, "template": true])
        })
        await bench.until { held(bench)?.template?.failed?.reason == why && bench.store.reading == 0 }
        stream.write(try Wire.frame("environment-changed-save-failed", id: 15, tagged("third")))
        await bench.until { held(bench)?.tag == "third" }
        #expect(held(bench)?.template?.failed?.reason == why && bench.store.reading == 0 && bench.gets.count(where: { $0 == read }) == 3, "with why held, nothing is read again")

        let (member, others) = try await opened(may: .init(change: true, setUp: false))
        others.write(try Wire.frame("environment-changed-save-failed", id: 13))
        await member.until { held(member)?.template?.failed != nil }
        others.write(try Wire.frame("environment-changed-save-failed", id: 14, tagged("second")))
        await member.until { held(member)?.tag == "second" }
        #expect(held(member)?.template?.failed?.reason == nil && member.store.reading == 0 && member.gets.count(where: { $0 == read }) == 1, "who does not build and edit asks nothing")
    }

    /// What the reader may do of the template does not turn on its state: an edit opened, a save begun and a build running each
    /// move what is held, keep what they may do as last read, and ask nothing.
    @Test func anEditOrABuildThatMovesKeepsWhatTheReaderMayDoAndAsksNothing() async throws {
        let (bench, stream) = try await opened()
        stream.write(try Wire.frame("environment-changed-editing", id: 13))
        await bench.until { held(bench)?.template?.editing?.phase == .known(.open) }
        #expect(bench.store.reading == 0, "an edit opened is read by no one again")
        stream.write(try Wire.frame("environment-changed-saving", id: 14))
        await bench.until { held(bench)?.template?.editing?.phase == .known(.saving) }
        stream.write(try Wire.frame("environment-changed-taken-over", id: 15))
        await bench.until { held(bench)?.template?.editing?.phase == .known(.takingOver) }
        stream.write(try Wire.frame("environment-changed-building", id: 16))
        await bench.until { held(bench)?.template?.state == .known(.building) }
        #expect(held(bench)?.template?.editing == nil && held(bench)?.may == builds && bench.store.reading == 0, "nothing is read again")
    }

    /// Each verb is sent once, with what it names and no more; its answer is the Environment where it is held, which an event below
    /// it does not take back and one above it moves on; it is kept as taken until its screen lets it go.
    @Test(arguments: asks.indices)
    func anAskIsSentOnceAndItsAnswerPlacedWhichAnOlderEventDoesNotUndo(_ index: Int) async throws {
        let (ask, verb, body) = asks[index]
        let (bench, stream) = try await opened()
        bench.store.ask(template: environed, ask)
        #expect(bench.store.templateWrite == TemplateWrite(channel: environed, ask: ask, outcome: .underWay))
        let post = try await bench.asked("POST \(path)/template:\(verb)")
        #expect(post.request.body.map { String(decoding: $0, as: UTF8.self) } == body)
        bench.store.ask(template: environed, .discard)
        bench.store.settleTemplateWrite()
        #expect(bench.desk.asked.count == 0 && bench.store.templateWrite?.ask == ask, "nothing is sent, and nothing let go, while one is on its way")
        post.answer(try Wire.answer("environment-template-\(verb)", seq: 20))
        await bench.until { bench.store.templateWrite?.outcome != .underWay }
        let answered = try #require(held(bench)), read = try Self.read()
        #expect(bench.store.templateWrite?.outcome == .taken(answered) && answered.may == builds && answered != read)
        stream.write(try Wire.frame("environment-changed", id: 19) { $0["object"] = ($0["object"] as? [String: Any])?.merging(["tag": "older"]) { $1 } })
        await bench.until { bench.store.cursor == Cursor(19) }
        #expect(held(bench) == answered, "an event below the answer does not take it back")
        stream.write(try Wire.frame("environment-changed", id: 21) { $0["object"] = ($0["object"] as? [String: Any])?.merging(["tag": "later"]) { $1 } })
        await bench.until { held(bench)?.tag == "later" }
        bench.store.settleTemplateWrite()
        #expect(bench.store.templateWrite == nil)
    }

    /// A read that began before an ask was answered, and answers below it, does not show what the ask began: the answer stays.
    @Test func aReadAnsweredBelowAnAsksAnswerDoesNotUndoIt() async throws {
        let (bench, stream) = try await opened()
        stream.write(try Wire.frame("environment-changed-save-failed", id: 13))
        let read = try await bench.asked("GET \(path)")
        bench.store.ask(template: environed, .discard)
        try await bench.asked("POST \(path)/template:discard").answer(try Wire.answer("environment-template-discard", seq: 20))
        await bench.until { bench.store.templateWrite?.outcome != .underWay }
        let answered = try #require(held(bench))
        read.answer(try Wire.answer("environment", seq: 13))
        await bench.until { bench.store.reading == 0 }
        #expect(held(bench) == answered && answered.template?.editing?.phase == .known(.discarding))
    }

    /// The recorded Environment as the suite's reader read it.
    private static func read() throws -> ChannelEnvironment {
        try Endpoint.environment(channel: environed).decode(try Wire.answer("environment", seq: 12) { $0["may"] = ["change": true, "set_up": false, "template": true] })
    }

    /// Refused in words, the ask began nothing and says why; with no answer it is not confirmed, and never sent again by the store;
    /// a store stopped lets it go.
    @Test func anAskIsRefusedInTheServersWordsOrNotConfirmed() async throws {
        let (bench, _) = try await opened()
        let before = try #require(held(bench))
        bench.store.ask(template: environed, .edit)
        try await bench.asked("POST \(path)/template:edit").answer(try Wire.answer("refusal-template-someone-else", seq: 0))
        await bench.until { bench.store.templateWrite?.outcome != .underWay }
        let refusal = Refusal(code: .known(.conflict), message: "Someone else is editing this channel's template: take it over to edit it.")
        #expect(bench.store.templateWrite?.outcome == .refused(.refused(refusal)) && held(bench) == before)
        bench.store.ask(template: environed, .build)
        try await bench.asked("POST \(path)/template:build").reply(.failure(.unreachable("cut")))
        await bench.until { bench.store.templateWrite?.outcome != .underWay }
        #expect(bench.store.templateWrite == TemplateWrite(channel: environed, ask: .build, outcome: .unconfirmed(.unreachable("cut"))) && bench.desk.asked.count == 0)
        bench.store.stop()
        #expect(bench.store.templateWrite == nil)
    }
}
