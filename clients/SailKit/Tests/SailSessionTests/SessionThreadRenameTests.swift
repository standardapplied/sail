import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// A thread renamed from its header (WIRE.md 4zi): on its way, then the title its answer places shows on the thread and its row; a
/// blank title sent as null, untitled; a refusal said in the server's words and kept while its sheet shows; a late answer never
/// writing over a newer title the stream told; a company agent's desk offered no rename.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionThreadRenameTests {
    private var line: String {
        "PATCH /v1/threads/\(threadID)"
    }

    /// The thread open, its channel's list held, and its rename's sheet up.
    private func opened(at cursor: Int = 5) async throws -> (Bench, StreamDesk.Opened) {
        let bench = Bench()
        let stream = try await bench.launch(at: cursor)
        try await bench.open(channel: channelID, at: cursor)
        try await bench.open(thread: threadID, at: cursor)
        bench.store.showRename(of: threadID)
        return (bench, stream)
    }

    private func row(_ bench: Bench) -> ChannelThread? {
        bench.store.threads[channelID]?.first { $0.id == threadID }
    }

    /// The recorded rename's answer, as the bench's thread, at `seq`.
    private func renamed(_ name: String = "thread-renamed", seq: Int) throws -> HTTPResponse {
        try Wire.answer(name, seq: seq) { body in (body["id"], body["channel_id"]) = (threadID, channelID) }
    }

    private func sent(_ asked: StreamDesk.Asked) -> NSDictionary? {
        try? JSONSerialization.jsonObject(with: asked.request.body ?? Data()) as? NSDictionary
    }

    @Test func aRenameIsUnderWayThenItsTitleShowsOnTheThreadAndItsRow() async throws {
        let (bench, _) = try await opened()
        #expect(bench.store.thread?.title == "Launch checklist" && bench.store.renames(thread: threadID))
        #expect(bench.store.rename(thread: threadID, to: "  Launch checklist v2 "))
        #expect(bench.store.outcome(ofRename: threadID) == .underWay)
        #expect(!bench.store.rename(thread: threadID, to: "Again"), "nothing is sent while one is on its way")
        let rename = try await bench.asked(line)
        #expect(sent(rename)?["title"] as? String == "Launch checklist v2" && sent(rename)?["client_id"] is String)
        rename.answer(try renamed(seq: 6))
        await bench.until { bench.store.threadRenames.isEmpty }
        #expect(bench.store.thread?.title == "Launch checklist v2" && row(bench)?.title == "Launch checklist v2")
        #expect(bench.store.outcome(ofRename: threadID) == nil)
    }

    @Test func aBlankTitleIsSentAsNullAndTheThreadIsUntitled() async throws {
        let (bench, _) = try await opened()
        bench.store.rename(thread: threadID, to: "   ")
        let rename = try await bench.asked(line)
        #expect(sent(rename)?["title"] is NSNull)
        rename.answer(try renamed("thread-title-cleared", seq: 7))
        await bench.until { bench.store.threadRenames.isEmpty }
        #expect(bench.store.thread?.title == "" && row(bench)?.title == "")
    }

    @Test(arguments: ["refusal-thread-rename-forbidden", "refusal-thread-rename-desk", "refusal-thread-rename-too-long"])
    func aRefusalIsSaidInTheServersWordsAndTheTitleStays(name: String) async throws {
        let (bench, _) = try await opened()
        let words = try #require(((try Goldens.object("wire/\(name).json")["response"] as? [String: Any])?["body"] as? [String: Any])?["error"] as? [String: Any])["message"] as? String
        bench.store.rename(thread: threadID, to: "Bob rename")
        try await bench.asked(line).answer(try Wire.answer(name, seq: 0))
        await bench.until { bench.store.outcome(ofRename: threadID) != .underWay }
        #expect(bench.store.outcome(ofRename: threadID) == .refused(try #require(words)))
        #expect(bench.store.thread?.title == "Launch checklist")
        #expect(bench.store.rename(thread: threadID, to: "Bob rename"), "a refused rename may be sent again")
        _ = try await bench.asked(line)
    }

    /// The stream told a newer title while the rename's answer was on its way: the answer, older, changes nothing.
    @Test func aLateAnswerNeverWritesOverANewerTitleTheStreamTold() async throws {
        let (bench, stream) = try await opened()
        bench.store.rename(thread: threadID, to: "Launch checklist v2")
        let rename = try await bench.asked(line)
        stream.write(try Wire.frame("thread-changed-renamed", id: 9) { frame in
            (frame["thread_id"], frame["channel_id"]) = (threadID, channelID)
            var thread = frame["object"] as? [String: Any] ?? [:]
            (thread["id"], thread["channel_id"], thread["title"]) = (threadID, channelID, "Renamed by Ada")
            frame["object"] = thread
        })
        await bench.until { bench.store.thread?.title == "Renamed by Ada" }
        rename.answer(try renamed(seq: 8))
        await bench.until { bench.store.threadRenames.isEmpty }
        #expect(bench.store.thread?.title == "Renamed by Ada" && row(bench)?.title == "Renamed by Ada")
    }

    /// Save pressed, the sheet put away, the request then fails: the failure is let go as it lands, and the sheet opened again
    /// starts clean.
    @Test func aFailureThatLandsAfterItsSheetWentIsLetGo() async throws {
        let (bench, _) = try await opened()
        bench.store.rename(thread: threadID, to: "Launch checklist v2")
        let rename = try await bench.asked(line)
        bench.store.letGoRename(of: threadID)
        #expect(bench.store.outcome(ofRename: threadID) == .underWay, "one on its way is not let go with the sheet")
        rename.reply(.failure(.unreachable("lost")))
        await bench.until { bench.store.threadRenames.isEmpty }
        bench.store.showRename(of: threadID)
        #expect(bench.store.outcome(ofRename: threadID) == nil && bench.store.thread?.title == "Launch checklist")
    }

    /// The terminals' lists name a computer by its thread's title: a computer's thread told with another title, by the stream or by a
    /// rename's answer, tells them as a computer's change does; told with the title it had, or with no computer, it does not.
    @Test func aComputersThreadRetitledTellsTheTerminalsListsAndNoOtherChangeOfItDoes() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let workspace: [String: Any] = ["kind": "workspace", "state": "running"], none: [String: Any] = ["kind": "none", "state": "none"]
        func told(_ id: Int, _ title: String, computer: [String: Any]) async throws -> Bool {
            let before = bench.said.count
            stream.write(try Wire.frame("thread-changed-renamed", id: id) { frame in
                var thread = frame["object"] as? [String: Any] ?? [:]
                (thread["title"], thread["computer"]) = (title, computer)
                frame["object"] = thread
            })
            await bench.until { bench.store.cursor == Cursor(id) }
            return bench.said.dropFirst(before).contains { $0.contains(.computers) }
        }
        #expect(try await told(10, "Box", computer: workspace), "first told, its title not known")
        #expect(try await told(11, "Box", computer: workspace) == false, "the title it had")
        #expect(try await told(12, "Box renamed", computer: workspace))
        #expect(try await told(13, "Plain", computer: none) == false, "no computer")
    }

    @Test func aRenamedComputersThreadTellsTheTerminalsLists() async throws {
        let (bench, _) = try await opened()
        bench.store.rename(thread: threadID, to: "Launch checklist v2")
        let before = bench.said.count
        try await bench.asked(line).answer(try Wire.answer("thread-renamed", seq: 6) { body in
            (body["id"], body["channel_id"], body["computer"]) = (threadID, channelID, ["kind": "workspace", "state": "running"])
        })
        await bench.until { bench.store.threadRenames.isEmpty }
        #expect(bench.said.dropFirst(before).contains { $0.contains(.computers) })
    }

    @Test func aRenameOnItsWaySaysTheTitleItAsks() async throws {
        let (bench, _) = try await opened()
        #expect(bench.store.title(ofRename: threadID) == nil)
        bench.store.rename(thread: threadID, to: " ")
        #expect(bench.store.title(ofRename: threadID) == "")
        _ = try await bench.asked(line)
    }

    @Test func aCompanyAgentsDeskIsOfferedNoRename() async throws {
        let bench = Bench()
        _ = try await bench.launch(at: 3)
        let routine = try #require(((try Goldens.object("wire-next/routine-desk-thread.json")["response"] as? [String: Any])?["body"] as? [String: Any])?["routine"])
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 3) { $0["routine"] = routine })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 3))
        await bench.until { bench.store.thread != nil }
        #expect(bench.store.thread?.routine != nil && !bench.store.renames(thread: threadID))
        #expect(!bench.store.renames(thread: "00000000-0000-7000-8000-000000000999"), "a thread the store does not hold is offered none")
    }
}
