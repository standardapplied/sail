import Foundation
import SailAPI
import SailDesign
import Synchronization
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailSession
@testable import SailPhoneSessionDemo

/// The demo server's wire that keeps each rename it is sent, and can hold their answers back until let go, as a slow server does.
private final class Renames: Transport {
    let server: DemoServer
    private let held = Mutex(false)
    private let sent = Mutex<[HTTPRequest]>([])
    private let waiting = Mutex<[CheckedContinuation<Void, Never>]>([])

    init(_ server: DemoServer, holds: Bool = false) {
        self.server = server
        held.withLock { $0 = holds }
    }

    var renames: [HTTPRequest] {
        sent.withLock { $0 }
    }

    /// The answers held back go on, and those after them are not held.
    func letGo() {
        held.withLock { $0 = false }
        for waiter in waiting.withLock({ list in defer { list = [] }; return list }) { waiter.resume() }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        if request.method == .patch {
            sent.withLock { $0.append(request) }
            if held.withLock({ $0 }) { await withCheckedContinuation { waiter in waiting.withLock { $0.append(waiter) } } }
        }
        return try await server.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await server.open(request)
    }
}

/// A thread renamed from the title in its bar (WIRE.md 4zi), as its screen's model asks the store: the new title on its screen and
/// in its channel's list at once; a refusal said in the server's words, the title kept; a blank title sent as null and shown
/// untitled; a company agent's desk offered no rename; a late answer never writing over a newer title the stream told.
@MainActor
struct ThreadRenameTests {
    private func started(_ wire: Renames) async -> PhoneSession {
        let session = PhoneSession(client: SailClient(transport: wire, token: "demo"))
        session.start()
        _ = await Support.eventually { session.store.me != nil }
        return session
    }

    /// The screen of thread `id` on top, as the view runs it, its channel's list held.
    private func shown(_ session: PhoneSession, id: String = Support.ship) async -> ThreadModel {
        let model = ThreadModel(session: session, id: id)
        model.open()
        _ = await Support.eventually {
            if model.wantsChannel(onTop: true) { model.openChannel() }
            return model.screen() != nil && session.store.threads[Support.app] != nil
        }
        return model
    }

    private func row(_ session: PhoneSession, _ id: String = Support.ship) -> ChannelThread? {
        session.store.threads[Support.app]?.first { $0.id == id }
    }

    private func sentTitle(_ request: HTTPRequest?) -> Any? {
        (request?.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["title"]
    }

    @Test func aRenameShowsItsTitleOnTheThreadAndInItsChannelsList() async {
        let wire = Renames(DemoServer(goldens: Support.goldens))
        let session = await started(wire)
        let model = await shown(session)
        #expect(model.renames && model.title == "Ship terminal header")
        #expect(!model.renames(to: " Ship terminal header "), "the title it holds changes nothing")
        #expect(model.renames(to: "Ship the header") && model.rename(to: "Ship the header"))
        #expect(model.renaming == .underWay)
        #expect(await Support.eventually { model.renaming == nil })
        #expect(model.screen()?.head?.title == "Ship the header" && row(session)?.title == "Ship the header" && model.title == "Ship the header")
        #expect(sentTitle(wire.renames.first) as? String == "Ship the header")
    }

    @Test func aRefusalIsSaidInTheServersWordsAndTheTitleStays() async throws {
        let wire = Renames(DemoServer(goldens: Support.goldens, scripts: [ThreadRenameRefusals()]))
        let session = await started(wire)
        let model = await shown(session)
        model.showRename()
        model.rename(to: "Bob rename")
        #expect(await Support.eventually { model.renaming != .underWay })
        let words = try #require(try Support.goldens.exchange("refusal-thread-rename-forbidden").object()["error"] as? [String: Any])["message"] as? String
        #expect(model.renaming == .refused(try #require(words)))
        #expect(ThreadRenameSheet.refusal(model.renaming) == words)
        #expect(model.screen()?.head?.title == "Ship terminal header" && row(session)?.title == "Ship terminal header")
        model.letGoRename()
        #expect(model.renaming == nil, "the sheet gone, its refusal goes with it")
    }

    @Test func aBlankTitleIsSentAsNullAndTheThreadShowsUntitled() async {
        let wire = Renames(DemoServer(goldens: Support.goldens))
        let session = await started(wire)
        let model = await shown(session)
        model.rename(to: "  ")
        #expect(await Support.eventually { model.renaming == nil && wire.renames.count == 1 })
        #expect(sentTitle(wire.renames.first) is NSNull)
        #expect(model.screen()?.head?.title == ThreadWords.untitled && row(session)?.title == "" && model.title.isEmpty)
        #expect(!model.renames(to: ""), "an untitled thread left untitled changes nothing")
    }

    @Test func aCompanyAgentsDeskOffersNoRename() async {
        let session = await started(Renames(DemoServer(goldens: Support.goldens)))
        let desk = await shown(session, id: DemoThreads.Known.chiefOfStaff)
        #expect(desk.held?.routine != nil && !desk.renames)
        #expect(!ThreadModel(session: session, id: "00000000-0000-7000-8000-000000000998").renames, "a thread not held offers none")
    }

    /// The stream told a newer title while the rename's answer was held back: the answer, older, changes nothing on the screen or in
    /// the list.
    @Test func aLateAnswerNeverWritesOverANewerTitleTheStreamTold() async throws {
        let wire = Renames(DemoServer(goldens: Support.goldens), holds: true)
        let session = await started(wire)
        let model = await shown(session)
        model.rename(to: "Ship the header")
        #expect(await Support.eventually { wire.renames.count == 1 })
        let frame = try Support.goldens.frame("thread-changed-renamed")
        var data = try #require(try JSONSerialization.jsonObject(with: frame.data) as? [String: Any])
        var thread = try #require(data["object"] as? [String: Any])
        (thread["id"], thread["channel_id"], thread["title"]) = (Support.ship, Support.app, "Renamed by Ada")
        (data["object"], data["thread_id"], data["channel_id"]) = (thread, Support.ship, Support.app)
        #expect(await wire.server.emit(DemoServer.sse(frame.event, id: 1_000_000, data)))
        #expect(await Support.eventually { model.screen()?.head?.title == "Renamed by Ada" })
        wire.letGo()
        #expect(await Support.eventually { model.renaming == nil })
        #expect(model.screen()?.head?.title == "Renamed by Ada" && row(session)?.title == "Renamed by Ada")
    }
}
