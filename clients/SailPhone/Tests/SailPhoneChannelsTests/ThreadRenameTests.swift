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
        let waiters = held.withLock { holds in
            holds = false
            return waiting.withLock { list in
                defer { list = [] }
                return list
            }
        }
        for waiter in waiters { waiter.resume() }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        if request.method == .patch {
            sent.withLock { $0.append(request) }
            await withCheckedContinuation { waiter in
                let holds = held.withLock { holds in
                    if holds { waiting.withLock { $0.append(waiter) } }
                    return holds
                }
                if !holds { waiter.resume() }
            }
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
        var field = RenameField(title: model.renameTitle)
        #expect(model.save(field) == .close, "words not typed send nothing")
        field.type(" Ship terminal header ")
        #expect(model.save(field) == .close, "the title it holds changes nothing")
        field.type("Ship the header")
        #expect(model.save(field) == .send("Ship the header"))
        #expect(model.renaming == .underWay && model.save(field) == .wait)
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
        #expect(model.save(RenameField(typed: " ")) == .close, "an untitled thread left untitled changes nothing")
    }

    /// The sheet opened again while the person's rename is on its way: its field shows the title on its way, Save sends nothing,
    /// and the sheet goes once it lands; its words never send the old title back over the person's own.
    @Test func aSheetOpenedAgainWhileARenameIsOnItsWayShowsItAndSendsNothingBack() async {
        let wire = Renames(DemoServer(goldens: Support.goldens), holds: true)
        let session = await started(wire)
        let model = await shown(session)
        model.rename(to: "Ship the header")
        #expect(await Support.eventually { wire.renames.count == 1 })
        var reopened = RenameField(title: model.renameTitle)
        #expect(reopened.words == "Ship the header" && model.save(reopened) == .wait)
        #expect(!model.renameSettled(awaiting: true))
        wire.letGo()
        #expect(await Support.eventually { model.renameSettled(awaiting: true) })
        reopened.follow(model.renameTitle)
        #expect(model.save(reopened) == .close && wire.renames.count == 1, "the old title is never sent back")
    }

    /// Someone else renames the thread while the sheet is up and the person has typed nothing: the field follows their title, and
    /// Save sends nothing over it. Words the person typed are kept.
    @Test func aTitleTheStreamTellsWhileTheSheetIsUpIsFollowedUntilThePersonTypes() async throws {
        let wire = Renames(DemoServer(goldens: Support.goldens))
        let session = await started(wire)
        let model = await shown(session)
        var field = RenameField(title: model.renameTitle)
        var typed = RenameField(title: model.renameTitle)
        typed.type("Mine")
        let frame = try Support.goldens.frame("thread-changed-renamed")
        var data = try #require(try JSONSerialization.jsonObject(with: frame.data) as? [String: Any])
        var thread = try #require(data["object"] as? [String: Any])
        (thread["id"], thread["channel_id"], thread["title"]) = (Support.ship, Support.app, "Renamed by Ada")
        (data["object"], data["thread_id"], data["channel_id"]) = (thread, Support.ship, Support.app)
        #expect(await wire.server.emit(DemoServer.sse(frame.event, id: 1_000_000, data)))
        #expect(await Support.eventually { model.renameTitle == "Renamed by Ada" })
        field.follow(model.renameTitle)
        typed.follow(model.renameTitle)
        #expect(field.words == "Renamed by Ada" && model.save(field) == .close && wire.renames.isEmpty)
        #expect(typed.words == "Mine" && model.save(typed) == .send("Mine"))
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
