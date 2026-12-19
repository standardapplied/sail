import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The person's writes to their channels and their marks of threads done (I20), and what needs them (I19): each write is shown as
/// it asks while it is on its way and its answer places the channel as a command's answer does; a refusal is said in the server's
/// words and the channel shown as the server holds it; one whose answer never came is not known, sent again only when the person
/// asks; an archive or a leave forgets the channel; pinned channels list first; a channel's needs-you is the server's.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionChannelWritesTests {
    private func channel(_ bench: Bench, _ id: String = channelID) -> SidebarChannel? {
        bench.store.sidebar().lazy.compactMap { if case let .channel(channel) = $0, channel.id == id { channel } else { nil } }.first
    }

    /// The recorded answer of `name`, for the app channel.
    private func answer(_ name: String, seq: Int) throws -> HTTPResponse {
        try Wire.answer(name, seq: seq) { $0["id"] = channelID }
    }

    @Test func aRenameIsShownAtOnceAndItsAnswerPlacesTheChannel() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.write(.rename("platform"), channel: channelID)
        let renamed = try await bench.asked("PATCH /v1/channels/\(channelID)")
        #expect(try object(renamed.request.body) == ["name": "platform"])
        #expect(channel(bench)?.name == "platform" && bench.store.outcome(ofChannel: channelID) == .underWay)
        renamed.answer(try answer("channel-renamed", seq: 3))
        await bench.until { bench.store.channelWrites.isEmpty }
        #expect(bench.store.me?.channels.first?.name == "platform" && channel(bench)?.outcome == nil)
        bench.store.write(.rename("platform"), channel: channelID)
        #expect(bench.store.channelWrites.isEmpty, "a rename to the name it holds sends nothing")
    }

    /// A default agent is asked by its id and its answer places the channel; the one it has sends nothing; none is asked as `null`.
    @Test func aDefaultAgentIsAskedAndItsAnswerPlacesTheChannel() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.write(.defaultAgent(nil), channel: channelID)
        #expect(bench.store.channelWrites.isEmpty, "none asked of a channel with none sends nothing")
        bench.store.write(.defaultAgent("codex"), channel: channelID)
        let set = try await bench.asked("PATCH /v1/channels/\(channelID)")
        #expect(try object(set.request.body) == ["default_agent": "codex"] && bench.store.outcome(ofChannel: channelID) == .underWay)
        set.answer(try Wire.answer("channel-renamed", seq: 3) { $0["id"] = channelID; $0["name"] = "app"; $0["default_agent"] = "codex" })
        await bench.until { bench.store.channelWrites.isEmpty }
        #expect(bench.store.me?.channels.first?.defaultAgent == "codex" && channel(bench)?.name == "app")
        bench.store.write(.defaultAgent("codex"), channel: channelID)
        #expect(bench.store.channelWrites.isEmpty, "the default agent it has sends nothing")
        bench.store.write(.defaultAgent(nil), channel: channelID)
        let cleared = try await bench.asked("PATCH /v1/channels/\(channelID)")
        #expect(String(data: cleared.request.body ?? Data(), encoding: .utf8) == #"{"default_agent":null}"#)
        cleared.answer(try Wire.answer("channel-renamed", seq: 4) { $0["id"] = channelID; $0["name"] = "app" })
        await bench.until { bench.store.channelWrites.isEmpty }
        #expect(bench.store.me?.channels.first?.defaultAgent == nil)
    }

    /// A name another channel holds is refused in the server's words, the channel shown by the name it holds; Try again sends it
    /// as it was, and Discard lets it go.
    @Test func aNameTakenIsRefusedInTheServersWordsAndCanBeAskedAgainOrLetGo() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.write(.rename("taken"), channel: channelID)
        try await bench.asked("PATCH /v1/channels/\(channelID)").answer(try Wire.answer("refusal-channel-rename-taken", seq: 0))
        await bench.until { bench.store.channelWrites[channelID]?.failed != nil }
        #expect(bench.store.outcome(ofChannel: channelID) == .refused("Channel name 'taken' is already taken.") && channel(bench)?.name == "app")
        bench.store.write(.pin(true), channel: channelID)
        #expect(bench.store.channelWrites[channelID]?.kind == .pin(true), "another write of a channel whose write failed takes its place")
        try await bench.asked("PUT /v1/channels/\(channelID)/pin").answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await bench.until { bench.store.channelWrites[channelID]?.failed != nil }
        #expect(bench.store.outcome(ofChannel: channelID).map { if case .unconfirmed = $0 { true } else { false } } == true && channel(bench)?.pinned == false)
        bench.store.retry(channel: channelID)
        let again = try await bench.asked("PUT /v1/channels/\(channelID)/pin")
        #expect(try JSONDecoder().decode(Pinned.self, from: again.request.body ?? Data()) == Pinned(pinned: true) && channel(bench)?.pinned == true)
        again.answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await bench.until { bench.store.channelWrites[channelID]?.failed != nil }
        bench.store.discard(channel: channelID)
        #expect(bench.store.channelWrites.isEmpty && channel(bench)?.pinned == false && channel(bench)?.outcome == nil)
    }

    /// Mark all read, the notifications and the pin are each shown at once and placed by their answer.
    @Test func readNotificationsAndPinAreShownAtOnceAndPlacedByTheirAnswers() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: true)
        bench.store.write(.readAll, channel: channelID)
        let read = try await bench.asked("POST /v1/channels/\(channelID):read")
        #expect(try object(read.request.body) == [:] && channel(bench)?.unread == false)
        read.answer(try answer("channel-read-all", seq: 4))
        await bench.until { bench.store.channelWrites.isEmpty }
        bench.store.write(.notify(.needsYou), channel: channelID)
        let notify = try await bench.asked("PUT /v1/channels/\(channelID)/notifications")
        #expect(try object(notify.request.body) == ["level": "needs_you"] && channel(bench)?.notifications == .needsYou)
        notify.answer(try answer("channel-notifications", seq: 5))
        await bench.until { bench.store.channelWrites.isEmpty }
        bench.store.write(.pin(true), channel: channelID)
        try await bench.asked("PUT /v1/channels/\(channelID)/pin").answer(try answer("channel-pinned", seq: 6))
        await bench.until { bench.store.channelWrites.isEmpty }
        #expect(channel(bench)?.pinned == true && channel(bench)?.notifications == .needsYou && channel(bench)?.unread == false)
    }

    /// An archive shows the channel leaving while it is on its way; its answer forgets it.
    @Test func anArchiveForgetsTheChannelOnceAnswered() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.write(.archive, channel: channelID)
        let archived = try await bench.asked("POST /v1/channels/\(channelID):archive")
        #expect(archived.request.body == nil && channel(bench)?.leaving == true)
        archived.answer(HTTPResponse(status: 204, headers: ["seq": "7"], body: Data()))
        await bench.until { bench.store.me?.channels.isEmpty == true }
        #expect(bench.store.channelWrites.isEmpty && channel(bench) == nil)
    }

    /// A leave the server refuses (the last member) stays, said in its words, and the channel stays.
    @Test func aLeaveRefusedLeavesTheChannelAsItWas() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.write(.leave, channel: channelID)
        try await bench.asked("POST /v1/channels/\(channelID):leave").answer(try Wire.answer("refusal-channel-rename-taken", seq: 0))
        await bench.until { bench.store.channelWrites[channelID]?.failed != nil }
        #expect(channel(bench)?.leaving == false && bench.store.me?.channels.count == 1)
    }

    /// A channel's needs-you and its pin are the server's, told by `channel.changed`; pinned channels list first.
    @Test func needsYouAndThePinAreTheServersAndPinnedChannelsListFirst() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        #expect(channel(bench)?.needsYou == false)
        stream.write(try Wire.frame("channel-changed-needs-you", id: 15))
        await bench.until { bench.store.me?.channels.count == 2 }
        let ids = bench.store.sidebar().compactMap { if case let .channel(channel) = $0 { channel.id } else { nil } }
        #expect(ids.first == "00000000-0000-7000-8000-000000000059" && channel(bench, ids[0])?.needsYou == true && channel(bench, ids[0])?.pinned == true)
    }

    /// A thread marked done is shown done at once and placed by its answer; one whose answer never came is said not known.
    @Test func aThreadMarkedDoneIsShownDoneAtOnce() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open()
        bench.store.mark(thread: threadID, done: true)
        let done = try await bench.asked("POST /v1/threads/\(threadID):done")
        #expect(row(bench)?.done == true && row(bench)?.marking == .underWay)
        done.answer(try Wire.answer("thread-done", seq: 8) { body in (body["id"], body["channel_id"]) = (threadID, channelID) })
        await bench.until { bench.store.threadDoneWrites.isEmpty }
        #expect(row(bench)?.done == true && row(bench)?.marking == nil)
        bench.store.mark(thread: threadID, done: false)
        try await bench.asked("POST /v1/threads/\(threadID):reopen").answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await bench.until { bench.store.threadDoneWrites[threadID]?.failed != nil }
        #expect(row(bench)?.done == true, "shown as the server holds it once the mark failed")
        bench.store.discard(done: threadID)
        #expect(row(bench)?.marking == nil)
    }

    /// Mark all read's answer reads the channel's threads held up to its mark, as a channel read does: none is left new.
    @Test func markAllReadReadsTheThreadsHeld() async throws {
        let bench = Bench()
        _ = try await bench.launch(unread: true)
        try await bench.open()
        try #require(bench.store.channelScreen(channelID, now: .now)?.rows?.contains { $0.row.new } == true, "no thread was unread to begin with")
        bench.store.write(.readAll, channel: channelID)
        try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read-all", seq: 9) { body in
            (body["id"], body["read_up_to"]) = (channelID, 99)
        })
        await bench.until { bench.store.channelWrites.isEmpty }
        #expect(bench.store.channelScreen(channelID, now: .now)?.rows?.contains { $0.row.new } == false)
    }

    /// An event older than the person's own answer for a channel leaves what only they set of it (its pin, its notifications) as the
    /// answer said.
    @Test func anOlderEventLeavesWhatThePersonSet() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.write(.pin(true), channel: channelID)
        try await bench.asked("PUT /v1/channels/\(channelID)/pin").answer(try answer("channel-pinned", seq: 20))
        await bench.until { bench.store.channelWrites.isEmpty }
        stream.write(try Wire.frame("channel-changed-needs-you", id: 19) { frame in
            frame["channel_id"] = channelID
            frame["object"] = ["id": channelID, "name": "app", "agents_paused": false, "needs_you": true, "notifications": "all", "pinned": false, "unread": false]
        })
        await bench.until { channel(bench)?.needsYou == true }
        #expect(channel(bench)?.pinned == true && channel(bench)?.notifications == .needsYou)
    }

    /// A pin's body as the server reads it: decoded, not compared as `JSONSerialization`'s objects, whose `true` is an `NSNumber`
    /// that Linux Foundation does not hold equal to a Swift `Bool`.
    private struct Pinned: Decodable, Equatable {
        let pinned: Bool
    }

    private func row(_ bench: Bench) -> ThreadRowFacts? {
        bench.store.channelScreen(channelID, now: .now)?.rows?.first { $0.id == threadID }
    }
}
