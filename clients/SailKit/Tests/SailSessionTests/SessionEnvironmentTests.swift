import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

private let environed = "00000000-0000-7000-8000-000000000038"
private let path = "/v1/channels/\(environed)/environment"
private let bigger = EnvironmentChange(computer: .init(cpu: 8, memory: "16GB", disk: "100GB"))

/// The recorded `environment.changed` frame, its Environment told with `tag`.
private func retag(_ frame: inout [String: Any], _ tag: String) {
    var object = frame["object"] as? [String: Any] ?? [:]
    object["tag"] = tag
    frame["object"] = object
}

/// A channel's Environment (WIRE.md section 4): held only while a screen shows it, kept true by `environment.changed` under the store's
/// rules and read again after a break; a change of it is sent over its tag, and is changed (its answer placed, which an older event
/// does not undo), refused in the server's words, not confirmed, or stale with theirs read again.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionEnvironmentTests {
    /// The store launched with the Environment open, read at `seq`.
    private func opened(seq: Int = 12) async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(environment: environed)
        #expect(bench.store.environment?.isRead == false && bench.store.environment?.environment == nil)
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: seq))
        await bench.until { bench.store.environment?.isRead == true }
        return (bench, stream)
    }

    private func held(_ bench: Bench) -> ChannelEnvironment? {
        bench.store.environment?.environment
    }

    /// Held at a cursor, opening it again reads nothing: a pull reads it whatever is held, and returns as the read lands in place
    /// of it, as it fails with what is held kept, and as the screen goes with the read unanswered, which is then held by nothing.
    @Test func aPullReadsItAgainAndEndsAsItsReadLandsFailsOrItsScreenGoes() async throws {
        let (bench, _) = try await opened()
        let landing = Task { await bench.store.refresh(environment: environed) }
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: 20) { $0["tag"] = "pulled" })
        await landing.value
        #expect(held(bench)?.tag == "pulled" && bench.store.environment?.at == Cursor(20))
        let failing = Task { await bench.store.refresh(environment: environed) }
        try await bench.asked("GET \(path)").reply(.failure(.unreachable("gone")))
        await failing.value
        #expect(held(bench)?.tag == "pulled" && bench.store.failed[.environment(environed)] == nil, "held as it was, the pull's failure unsaid")
        let left = Task { await bench.store.refresh(environment: environed) }
        let unanswered = try await bench.asked("GET \(path)")
        bench.store.closeEnvironment()
        unanswered.answer(try Wire.answer("environment", seq: 30))
        await left.value
        #expect(bench.store.environment == nil && bench.store.pulls.isEmpty)
    }

    @Test func itIsReadWhileItShowsKeptTrueByItsEventsOnceAndLetGo() async throws {
        let (bench, stream) = try await opened()
        #expect(held(bench)?.tag == "9774e4831b84" && bench.store.environment?.at == Cursor(12))
        bench.store.open(environment: environed)
        #expect(bench.desk.asked.count == 0, "held: opening it again asks nothing")
        stream.write(try Wire.frame("environment-changed", id: 12))
        stream.write(try Wire.frame("environment-changed", id: 13) { $0["channel_id"] = elsewhere })
        await bench.until { bench.store.cursor == Cursor(13) }
        #expect(held(bench)?.tag == "9774e4831b84", "an event at its cursor, or of another channel, is not applied")
        stream.write(try Wire.frame("environment-changed", id: 14))
        await bench.until { held(bench)?.tag == "de3de696850a" }
        #expect(held(bench)?.repositories.map(\.path) == ["app", "web"] && held(bench)?.template?.stale == true)
        bench.store.closeEnvironment()
        #expect(bench.store.environment == nil)
        stream.write(try Wire.frame("environment-changed", id: 15))
        await bench.until { bench.store.cursor == Cursor(15) }
        #expect(bench.store.environment == nil && bench.desk.asked.count == 0)
    }

    /// An event says nothing of its reader: what they may do and which of their own workspaces kept their old size stay as last read.
    /// One that tells a new size being applied, or another count of workspaces that kept their old size, has the Environment read
    /// again for the reader's own; one that tells neither asks nothing.
    @Test func anEventKeepsTheReadersOwnAndReadsAgainWhenTheSizesCountMoves() async throws {
        let (bench, stream) = try await opened()
        #expect(held(bench)?.may == .init(change: true, setUp: false))
        stream.write(try Wire.frame("environment-changed", id: 13))
        await bench.until { held(bench)?.tag == "de3de696850a" }
        #expect(held(bench)?.may == .init(change: true, setUp: false) && bench.desk.asked.count == 0)
        let applying: [String: Any] = ["cpu": 8, "memory": "16GB", "disk": "100GB", "pending": true, "kept_old_size": 2]
        stream.write(try Wire.frame("environment-changed", id: 14) { frame in
            var object = frame["object"] as? [String: Any] ?? [:]
            object["computer"] = applying
            frame["object"] = object
        })
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: 14) { body in
            var computer = applying
            computer["failed"] = [["workspace": "t-1a2b3c4d", "reason": "The workspace is stopped."]]
            body["computer"] = computer
        })
        await bench.until { held(bench)?.computer?.kept.count == 1 }
        stream.write(try Wire.frame("environment-changed", id: 15) { frame in
            var object = frame["object"] as? [String: Any] ?? [:]
            (object["computer"], object["tag"]) = (["cpu": 8, "memory": "16GB", "disk": "100GB", "kept_old_size": 2], "later")
            frame["object"] = object
        })
        await bench.until { held(bench)?.tag == "later" }
        #expect(held(bench)?.computer?.kept == [.init(workspace: "t-1a2b3c4d", reason: "The workspace is stopped.")] && held(bench)?.computer?.applying == false)
        #expect(held(bench)?.may == .init(change: true, setUp: false) && bench.desk.asked.count == 0)
    }

    /// What the reader may do turns on whether the channel is set up, which an event alone does not say for them: one that tells it
    /// set up, or no longer set up, has the Environment read again, and the read's `may` held.
    @Test func anEventThatTellsItSetUpOrNotReadsWhatTheReaderMayDoAgain() async throws {
        let (bench, stream) = try await opened()
        stream.write(try Wire.frame("environment-changed", id: 13) { frame in
            var object = frame["object"] as? [String: Any] ?? [:]
            (object["set_up"], object["repositories"], object["computer"], object["template"]) = (false, [], nil, nil)
            frame["object"] = object
        })
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: 13) { body in
            (body["set_up"], body["repositories"], body["computer"], body["template"]) = (false, [], nil, nil)
            body["may"] = ["change": false, "set_up": true, "template": false]
        })
        await bench.until { held(bench)?.may == .init(change: false, setUp: true) }
        #expect(held(bench)?.setUp == false && bench.desk.asked.count == 0)
    }

    @Test func aReadThatFailedIsSaidAndAskedAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(environment: environed)
        try await bench.asked("GET \(path)").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.environment(environed)] != nil }
        bench.store.retry(.environment(environed))
        #expect(bench.store.failed[.environment(environed)] == nil)
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: 12))
        await bench.until { bench.store.environment?.isRead == true }
        bench.store.closeEnvironment()
        #expect(bench.store.failed[.environment(environed)] == nil)
    }

    /// A build seen running and then ready is kept as built until the Environment is let go, or another build begins.
    @Test func aBuildThatFinishesWhileItIsHeldIsKeptAsBuilt() async throws {
        let (bench, stream) = try await opened()
        stream.write(try Wire.frame("environment-changed-building", id: 15))
        await bench.until { held(bench)?.template?.state == .known(.building) }
        #expect(bench.store.environment?.built == nil)
        let build = held(bench)?.template?.build
        stream.write(try Wire.frame("environment-changed", id: 16) { frame in
            var object = frame["object"] as? [String: Any] ?? [:]
            var template = object["template"] as? [String: Any] ?? [:]
            (template["version"], template["stale"]) = ("v6", false)
            object["template"] = template
            frame["object"] = object
        })
        await bench.until { held(bench)?.template?.version == "v6" }
        #expect(bench.store.environment?.built == build && build != nil)
        stream.write(try Wire.frame("environment-changed-building", id: 17))
        await bench.until { held(bench)?.template?.state == .known(.building) }
        #expect(bench.store.environment?.built == nil)
    }

    /// A build kept as built is the template's as that build left it: it is kept across events that tell nothing of the template,
    /// let go when an edit opens, not claimed again by the version a save leaves, nor kept over a version that moved with no build
    /// seen (a save whose edit was never heard); a build seen running and ready after that is kept as built again.
    @Test func aBuildKeptAsBuiltIsLetGoByAnEditOrASaveAndKeptAgainByALaterBuild() async throws {
        let (bench, stream) = try await opened()
        let ready = { (id: Int, version: String, tag: String, editing: [String: Any]?) in
            try Wire.frame("environment-changed", id: id) { frame in
                var object = frame["object"] as? [String: Any] ?? [:]
                var template = object["template"] as? [String: Any] ?? [:]
                (template["version"], template["stale"], template["editing"]) = (version, false, editing)
                (object["template"], object["tag"]) = (template, tag)
                frame["object"] = object
            }
        }
        let built = { (from: Int, version: String) in
            stream.write(try Wire.frame("environment-changed-building", id: from))
            await bench.until { held(bench)?.template?.state == .known(.building) }
            stream.write(try ready(from + 1, version, "built-\(version)", nil))
            await bench.until { held(bench)?.tag == "built-\(version)" }
        }
        try await built(15, "v6")
        let build = try #require(bench.store.environment?.built)
        stream.write(try ready(17, "v6", "unrelated", nil))
        await bench.until { held(bench)?.tag == "unrelated" }
        #expect(bench.store.environment?.built == build, "an event that tells nothing of the template keeps it")
        stream.write(try ready(18, "v6", "editing", ["by": "fde_00000000000000000000000000000003", "phase": "open", "since": "2026-11-11T09:00:00.656Z"]))
        await bench.until { held(bench)?.tag == "editing" }
        #expect(held(bench)?.template?.editing != nil && bench.store.environment?.built == nil, "an edit lets it go")
        stream.write(try ready(19, "v7", "saved", nil))
        await bench.until { held(bench)?.tag == "saved" }
        #expect(held(bench)?.template?.version == "v7" && bench.store.environment?.built == nil, "a save's version is not a build's")
        try await built(20, "v8")
        #expect(bench.store.environment?.built == build, "a later build is kept as built again")
        stream.write(try ready(22, "v9", "saved-unheard", nil))
        await bench.until { held(bench)?.tag == "saved-unheard" }
        #expect(bench.store.environment?.built == nil, "a version that moved with no build seen is not that build's")
    }

    /// A rebuild of a ready template that fails leaves the version it began over current: `ready` with the build's reason (WIRE.md
    /// 4l), which is not kept as built; nor is a build followed by an edit, the template no longer as the build left it; a build
    /// that ends ready at a new version with no reason is.
    @Test func aRebuildThatFailedOrAnEditAfterABuildIsNotKeptAsBuilt() async throws {
        let (bench, stream) = try await opened()
        let recorded = try Goldens.object("wire/stream-environment-changed-building.json")["data"] as? [String: Any]
        let running = try #require(((recorded?["object"] as? [String: Any])?["template"] as? [String: Any])?["build"] as? [String: Any])
        let told = { (id: Int, template: [String: Any]) in
            try Wire.frame("environment-changed", id: id) { frame in
                var object = frame["object"] as? [String: Any] ?? [:]
                (object["template"], object["tag"]) = (template.merging(["stale": false]) { $1 }, "told-\(id)")
                frame["object"] = object
            }
        }
        let ended = running.merging(["step": 18, "ended_at": "2026-11-11T08:40:00.000Z"]) { $1 }
        let failed = ended.merging(["reason": "The runner could not finish that."]) { $1 }
        let steps: [(template: [String: Any], kept: Bool, why: String)] = [
            (["state": "ready", "version": "v3", "build": failed], false, "a rebuild that failed leaves v3 current with its reason"),
            (["state": "ready", "version": "v3", "build": ended, "editing": ["by": "fde_00000000000000000000000000000003", "phase": "open", "since": "2026-11-11T09:00:00.656Z"]], false, "an edit"),
            (["state": "ready", "version": "v4", "build": ended], true, "a build that ended ready at a new version"),
        ]
        for (index, step) in steps.enumerated() {
            let id = 13 + 2 * index
            stream.write(try told(id, ["state": "building", "version": "v3", "build": running]))
            stream.write(try told(id + 1, step.template))
            await bench.until { held(bench)?.tag == "told-\(id + 1)" }
            let built = bench.store.environment?.built
            #expect((built != nil) == step.kept && built?.reason == nil && bench.desk.asked.count == 0, "\(step.why)")
        }
        #expect(bench.store.environment?.built?.endedAt != nil)
    }

    /// A build seen running ends while the stream is down and someone saves a version after it: the read again says `ready` at the
    /// saved version with the build's record, and the save's version is not said built.
    @Test func aVersionSavedAfterABuildThatEndedUnseenIsNotKeptAsBuilt() async throws {
        let (bench, stream) = try await opened()
        stream.write(try Wire.frame("environment-changed-building", id: 13))
        await bench.until { held(bench)?.template?.state == .known(.building) }
        let recorded = try Goldens.object("wire/stream-environment-changed-building.json")["data"] as? [String: Any]
        let running = try #require(((recorded?["object"] as? [String: Any])?["template"] as? [String: Any])?["build"] as? [String: Any])
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: 20) { body in
            var template = body["template"] as? [String: Any] ?? [:]
            (template["version"], template["saved_at"]) = ("v5", "2026-11-11T08:50:00.000Z")
            template["build"] = running.merging(["step": 18, "ended_at": "2026-11-11T08:40:00.000Z"]) { $1 }
            body["template"] = template
        })
        _ = try #require(await bench.desk.opened.next())
        #expect(held(bench)?.template?.version == "v5" && bench.store.environment?.built == nil)
    }

    /// The change is sent over its tag; its answer is the Environment's version where it is held, which an event below it does not
    /// take back and one above it moves on; it is kept as changed until its screen lets it go.
    @Test func aChangesAnswerIsPlacedAndAnOlderEventDoesNotUndoIt() async throws {
        let (bench, stream) = try await opened()
        bench.store.change(environment: environed, bigger, tag: "9774e4831b84")
        let put = try await bench.asked("PUT \(path)"), body = try SailJSON.encode(bigger)
        #expect(put.request.headers["If-Match"] == "9774e4831b84" && put.request.body == body)
        bench.store.change(environment: environed, EnvironmentChange(), tag: "9774e4831b84")
        #expect(bench.desk.asked.count == 0, "nothing is sent while a change is on its way")
        put.answer(try Wire.answer("environment-put", seq: 20))
        await bench.until { bench.store.environmentWrite?.outcome != .underWay }
        let answered = try #require(held(bench))
        #expect(bench.store.environmentWrite?.outcome == .changed(answered) && answered.repositories.map(\.path) == ["app", "web"] && answered.tag == "de3de696850a")
        stream.write(try Wire.frame("environment-changed", id: 19) { retag(&$0, "older") })
        await bench.until { bench.store.cursor == Cursor(19) }
        #expect(held(bench) == answered, "an event below the answer does not take it back")
        stream.write(try Wire.frame("environment-changed", id: 21) { retag(&$0, "later") })
        await bench.until { held(bench)?.tag == "later" }
        bench.store.settleEnvironmentWrite()
        #expect(bench.store.environmentWrite == nil)
    }

    /// Refused in words, the change made nothing and says why; with no answer it is not confirmed, and never sent again by the store.
    @Test func aChangeIsRefusedInTheServersWordsOrNotConfirmed() async throws {
        let (bench, _) = try await opened()
        bench.store.change(environment: environed, bigger, tag: "9774e4831b84")
        try await bench.asked("PUT \(path)").answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        await bench.until { bench.store.environmentWrite?.outcome != .underWay }
        guard case let .refused(.refused(refusal))? = bench.store.environmentWrite?.outcome else {
            Issue.record("not refused: \(String(describing: bench.store.environmentWrite))")
            return
        }
        #expect(refusal.message == "Only people who may configure projects change a channel's Environment.")
        bench.store.change(environment: environed, bigger, tag: "9774e4831b84")
        try await bench.asked("PUT \(path)").reply(.failure(.unreachable("cut")))
        await bench.until { bench.store.environmentWrite?.outcome != .underWay }
        #expect(bench.store.environmentWrite?.outcome == .unconfirmed(.unreachable("cut")) && bench.desk.asked.count == 0)
    }

    /// Refused as stale, the Environment is read again and held, and the outcome carries it; when that read fails the refusal is
    /// said as it came.
    @Test func aStaleChangeReadsTheEnvironmentAgainAndCarriesTheirs() async throws {
        let (bench, _) = try await opened()
        bench.store.change(environment: environed, bigger, tag: "9774e4831b84")
        try await bench.asked("PUT \(path)").answer(try Wire.answer("refusal-environment-stale", seq: 0))
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: 18) { $0["tag"] = "theirs" })
        await bench.until { bench.store.environmentWrite?.outcome != .underWay }
        let theirs = try #require(held(bench))
        #expect(theirs.tag == "theirs" && bench.store.environmentWrite?.outcome == .stale(theirs: theirs) && bench.store.environment?.at == Cursor(18))
        bench.store.change(environment: environed, bigger, tag: "theirs")
        let again = try await bench.asked("PUT \(path)")
        #expect(again.request.headers["If-Match"] == "theirs")
        again.answer(try Wire.answer("refusal-environment-stale", seq: 0))
        try await bench.asked("GET \(path)").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.environmentWrite?.outcome != .underWay }
        guard case let .refused(.refused(refusal))? = bench.store.environmentWrite?.outcome else {
            Issue.record("not refused: \(String(describing: bench.store.environmentWrite))")
            return
        }
        #expect(refusal.code == .known(.preconditionFailed) && refusal.message == "The Environment changed since you read it.")
    }

    /// After a break the Environment is read again and held in place of what was; one whose read again fails stays as it was, at no
    /// cursor, its failure said.
    @Test func itIsReadAgainAfterABreak() async throws {
        let (bench, stream) = try await opened()
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 20))
        try await bench.asked("GET \(path)").answer(try Wire.answer("environment", seq: 20) { $0["tag"] = "again" })
        let opened = try #require(await bench.desk.opened.next())
        #expect(held(bench)?.tag == "again" && bench.store.environment?.at == Cursor(20))
        try await breakStream(bench, opened)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET \(path)").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.environment(environed)] != nil }
        #expect(held(bench)?.tag == "again" && bench.store.environment?.isRead == false)
    }

    /// The channel taken away takes its Environment.
    @Test func aChannelRemovedTakesItsEnvironment() async throws {
        let (bench, stream) = try await opened()
        stream.write(try Wire.frame("channel-removed", id: 13) { $0["channel_id"] = environed })
        await bench.until { bench.store.cursor == Cursor(13) }
        #expect(bench.store.environment == nil)
    }
}
