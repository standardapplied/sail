import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailSession
@testable import SailShell
import Testing

/// New Channel from the channels sidebar's head, over the section's window, which is never ordered in: what the sheet offers as the
/// name is typed, the channel shown at once in the sidebar while it is created, the sheet kept with the name on a refusal, a create
/// sent again under its client id, and nothing sent once the store no longer asks.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NewChannelTests {
    static let made = "00000000-0000-7000-8000-000000000011"

    init() {
        ExitWatch.install()
    }

    /// The section launched with its channel read, and New Channel asked.
    static func asked() async throws -> (ChannelsViewTests.Bench, NewChannelSheet) {
        let (bench, asking, _) = try await streaming()
        return (bench, asking)
    }

    /// As ``asked()``, with the section's stream.
    static func streaming() async throws -> (ChannelsViewTests.Bench, NewChannelSheet, StreamDesk.Opened) {
        let bench = try ChannelsViewTests.Bench()
        let stream = try await bench.launch()
        try await bench.answerChannel()
        #expect(bench.view.sidebar.newChannel.isEnabled)
        CreateProjectSheetTests.press(bench.view.sidebar.newChannel)
        let asking = try #require(bench.view.newChannel)
        #expect(bench.window.attachedSheet === asking.sheet.window)
        return (bench, asking, stream)
    }

    static func type(_ name: String, in asking: NewChannelSheet) throws {
        let field = try #require(asking.sheet.field?.field)
        field.stringValue = name
        asking.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    @Test func createIsOffUntilTheNameKeepsTheRuleWhichIsSaidUnderIt() async throws {
        let (bench, asking) = try await Self.asked()
        let sheet = asking.sheet, field = try #require(sheet.field)
        #expect(!sheet.confirm.isEnabled && sheet.cancel.isEnabled && field.error == nil)
        try Self.type("Design Team", in: asking)
        #expect(!sheet.confirm.isEnabled && field.error == "Lowercase letters, digits and dashes only." && field.remedy == "Try design-team.")
        CreateProjectSheetTests.press(sheet.confirm)
        try Self.type("design-team", in: asking)
        #expect(sheet.confirm.isEnabled && field.error == nil && field.remedy == nil)
        #expect(bench.desk.asked.count == 0 && bench.store.pending.isEmpty)
    }

    /// The channel shows at once in the sidebar, dimmed and not to be chosen, while the sheet waits; the answer ends the sheet and
    /// the channel made is chosen and read.
    @Test func aCreatedChannelShowsAtOnceAndIsOpenedWhenTheServerAnswers() async throws {
        let (bench, asking) = try await Self.asked()
        try Self.type("design", in: asking)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let create = try await bench.asked("POST /v1/channels")
        let id = try #require(asking.sent?.clientID)
        let pending = try #require(bench.view.sidebar.rows.first { $0.id == id.rawValue })
        #expect(pending.row == ChannelRow(name: "design", pending: true) && bench.view.sidebar.rows.map(\.row.name) == ["app", "design", "This Mac"])
        #expect(asking.facts.stage == .creating && !(asking.sheet.field?.isEnabled ?? true) && !asking.sheet.cancel.isEnabled && asking.sheet.confirm.busyWord == "Creating")
        #expect(try Self.key(#selector(NSResponder.cancelOperation(_:)), in: asking))
        #expect(bench.window.attachedSheet === asking.sheet.window, "Esc ended the sheet while its create was under way")
        create.answer(try Wire.answer("channel-created", seq: 7) { $0["id"] = Self.made; $0["name"] = "design" })
        await bench.until { bench.view.newChannel == nil }
        #expect(bench.store.outcome(of: id) == nil, "the made create is let go with its sheet")
        _ = try await bench.asked("GET /v1/channels/\(Self.made)/threads?limit=50")
        #expect(bench.window.attachedSheet == nil && bench.view.newChannel == nil && bench.view.chosen == Self.made)
        #expect(bench.view.sidebar.rows.map(\.id) == [Wire.channel, Self.made, ChannelsSidebar.thisMac] && bench.view.sidebar.list.chosen == Self.made)
    }

    /// The create answered while the section is hidden (another section shown) chooses nothing there, where a question about the
    /// thread's file would stand over that section; shown again, the channel made is chosen.
    @Test func aChannelMadeWhileHiddenIsChosenOnceShown() async throws {
        let (bench, asking) = try await Self.asked()
        try Self.type("design", in: asking)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let create = try await bench.asked("POST /v1/channels")
        bench.view.isHidden = true
        create.answer(try Wire.answer("channel-created", seq: 7) { $0["id"] = Self.made; $0["name"] = "design" })
        await bench.until { bench.view.newChannel == nil && bench.store.me?.channels.contains { $0.id == Self.made } == true }
        #expect(bench.view.chosen == Wire.channel, "a hidden section chose the channel made")
        bench.view.isHidden = false
        bench.view.shown()
        #expect(bench.view.chosen == Self.made)
    }

    /// The create answered while the person is read again after a break: the channel is chosen, and chosen again once the person's
    /// channels hold it, though a read of the person older than the answer let it go a moment (passes whether or not the store's read
    /// lets it go).
    @Test func aChannelMadeDuringAReadOfThePersonStaysChosen() async throws {
        let (bench, asking, stream) = try await Self.streaming()
        let me = try await Self.madeDuringARead(bench, asking, stream)
        me.answer(try Wire.answer("me", seq: 3) { $0["channels"] = [ChannelsViewTests.app] })
        let answering = Self.answerReads(bench)
        defer { answering.cancel() }
        let reopened = try #require(await bench.desk.opened.next())
        reopened.write(Wire.hello(), try Wire.frame("channel-added", id: 5) { $0["object"] = Self.design }, Wire.live(cursor: 5))
        await bench.until { bench.view.chosen == Self.made && bench.store.me?.channels.count == 2 && bench.store.connection == .live }
        #expect(bench.view.sidebar.list.chosen == Self.made)
    }

    /// A channel the person chooses themself after making one keeps the selection: the one made, held again, does not take it.
    @Test func aChannelChosenAfterOneIsMadeKeepsTheSelection() async throws {
        let (bench, asking, stream) = try await Self.streaming()
        let me = try await Self.madeDuringARead(bench, asking, stream)
        bench.view.sidebar.onChoose(Wire.channel)
        me.answer(try Wire.answer("me", seq: 3) { $0["channels"] = [ChannelsViewTests.app] })
        let answering = Self.answerReads(bench)
        defer { answering.cancel() }
        let reopened = try #require(await bench.desk.opened.next())
        reopened.write(Wire.hello(), try Wire.frame("channel-added", id: 5) { $0["object"] = Self.design }, Wire.live(cursor: 5))
        await bench.until { bench.store.me?.channels.count == 2 && bench.store.connection == .live }
        #expect(bench.view.chosen == Wire.channel)
    }

    /// The Inbox chosen after a channel is made keeps it: the channel made, let go by a later read of the person and held again,
    /// does not pull the person out of it.
    @Test func theInboxChosenAfterAChannelIsMadeKeepsIt() async throws {
        let (bench, asking, stream) = try await Self.streaming()
        let me = try await Self.madeDuringARead(bench, asking, stream)
        bench.view.showInbox()
        me.answer(try Wire.answer("me", seq: 9) { $0["channels"] = [ChannelsViewTests.app] })
        let answering = Self.answerReads(bench, inbox: true)
        defer { answering.cancel() }
        let reopened = try #require(await bench.desk.opened.next())
        reopened.write(Wire.hello(), try Wire.frame("channel-added", id: 10) { $0["object"] = Self.design }, Wire.live(cursor: 10))
        await bench.until { bench.store.me?.channels.count == 2 && bench.store.connection == .live }
        #expect(bench.view.inboxChosen && bench.view.sidebar.list.chosen == ChannelsSidebar.inbox)
    }

    static let design: [String: Any] = ["id": made, "name": "design", "agents_paused": false, "unread": false]

    /// The stream broken and the person read again, that read held; meanwhile the create of `design` answered and its channel chosen.
    /// The held read of the person.
    static func madeDuringARead(_ bench: ChannelsViewTests.Bench, _ asking: NewChannelSheet, _ stream: StreamDesk.Opened) async throws -> StreamDesk.Asked {
        try type("design", in: asking)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let create = try await bench.asked("POST /v1/channels")
        stream.writer.finish()
        try await ChannelsViewTests.waitToReconnect(bench.clock)
        bench.store.reconnectNow()
        let me = try await bench.asked("GET /v1/me")
        create.answer(try Wire.answer("channel-created", seq: 7) { $0["id"] = made; $0["name"] = "design" })
        await bench.until { bench.view.chosen == made }
        return me
    }

    /// Every read of a channel's threads or members answered, empty and at 3, and the inbox's where `inbox` says, until cancelled.
    static func answerReads(_ bench: ChannelsViewTests.Bench, inbox: Bool = false) -> Task<Void, Never> {
        Task { @MainActor in
            while let asked = await bench.desk.asked.next(), !Task.isCancelled {
                if inbox, asked.line.hasPrefix("GET /v1/inbox") {
                    asked.answer((try? Wire.answer("inbox", seq: 3) { $0["items"] = []; $0["inbox_open"] = 0 }) ?? HTTPResponse(status: 500, body: Data()))
                } else if asked.line.hasSuffix("/members") {
                    asked.answer((try? Wire.answer("channel-members", seq: 3)) ?? HTTPResponse(status: 500, body: Data()))
                } else if asked.line.contains("/threads?") {
                    asked.answer((try? Wire.answer("channel-threads", seq: 3) { $0["threads"] = []; $0["next"] = nil }) ?? HTTPResponse(status: 500, body: Data()))
                }
            }
        }
    }

    /// Return or Escape given to the name's field as its editor gives it: whether the sheet took it.
    static func key(_ selector: Selector, in asking: NewChannelSheet) throws -> Bool {
        let field = try #require(asking.sheet.field?.field)
        return asking.control(field, textView: NSTextView(), doCommandBy: selector)
    }

    @Test func escapeInTheNameCancelsAndReturnCreates() async throws {
        let (bench, asking) = try await Self.asked()
        try Self.type("design", in: asking)
        #expect(try Self.key(#selector(NSResponder.insertNewline(_:)), in: asking))
        try await bench.asked("POST /v1/channels").answer(try Wire.answer("refusal-client-id-reused", seq: 3) { body in
            body["error"] = ["code": "conflict", "field_errors": [], "message": "Channel name 'design' is already taken."]
        })
        await bench.until { asking.facts.stage != .creating }
        #expect(!(try Self.key(#selector(NSResponder.moveLeft(_:)), in: asking)) && bench.window.attachedSheet === asking.sheet.window)
        #expect(try Self.key(#selector(NSResponder.cancelOperation(_:)), in: asking))
        #expect(bench.window.attachedSheet == nil && bench.view.newChannel == nil && bench.store.pending.isEmpty)
    }

    /// A refusal is said under the name, which stays; Create again sends the same body under the same client id; another name is a
    /// new create, the refused one let go.
    @Test func aRefusalKeepsTheSheetAndTheNameAndIsSentAgainUnderItsClientID() async throws {
        let (bench, asking) = try await Self.asked()
        try Self.type("design", in: asking)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let first = try await bench.asked("POST /v1/channels")
        first.answer(try Wire.answer("refusal-client-id-reused", seq: 3) { body in
            body["error"] = ["code": "conflict", "field_errors": [], "message": "Channel name 'design' is already taken."]
        })
        await bench.until { asking.facts.stage != .creating }
        #expect(bench.window.attachedSheet === asking.sheet.window && asking.name == "design")
        #expect(asking.sheet.field?.error == "Channel name 'design' is already taken." && asking.sheet.confirm.isEnabled && asking.sheet.cancel.isEnabled)
        #expect(bench.view.sidebar.rows.map(\.row.name) == ["app", "This Mac"])
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let again = try await bench.asked("POST /v1/channels")
        #expect(again.request.body == first.request.body)
        again.answer(try Wire.answer("refusal-client-id-reused", seq: 3) { body in
            body["error"] = ["code": "conflict", "field_errors": [], "message": "Channel name 'design' is already taken."]
        })
        await bench.until { asking.facts.stage != .creating }
        try Self.type("design-2", in: asking)
        #expect(asking.sheet.field?.error == nil)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let renamed = try await bench.asked("POST /v1/channels")
        let body = try #require(try JSONSerialization.jsonObject(with: renamed.request.body ?? Data()) as? [String: String])
        let firstID = try #require(try JSONSerialization.jsonObject(with: first.request.body ?? Data()) as? [String: String])["client_id"]
        #expect(body["name"] == "design-2" && body["client_id"] != firstID && bench.store.pending.map(\.text) == ["design-2"])
    }

    /// An answer that never came may follow a channel the server made: the name is locked and Create asks again under the same
    /// client id; Cancel leaves it, not confirmed, to the store, which asks again at once, and the channel made shows once.
    @Test func aCreateNotKnownLocksTheNameAndIsNeverMadeTwice() async throws {
        let (bench, asking) = try await Self.asked()
        try Self.type("design", in: asking)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let first = try await bench.asked("POST /v1/channels")
        first.reply(.failure(.unreachable("gone")))
        await bench.until { asking.facts.stage != .creating }
        let field = try #require(asking.sheet.field)
        #expect(asking.facts.stage == .unconfirmed && !field.isEnabled && field.error == "Not known whether it was made." && field.remedy == "Create asks again.")
        #expect(asking.sheet.confirm.isEnabled && asking.sheet.cancel.isEnabled && bench.view.sidebar.rows.map(\.row) == [ChannelRow(name: "app", unread: true), ChannelRow(name: "design", pending: true, unconfirmed: true), .thisMac()])
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let again = try await bench.asked("POST /v1/channels")
        #expect(again.request.body == first.request.body)
        again.reply(.failure(.unexpected(route: "POST /v1/channels", status: 502)))
        await bench.until { asking.facts.stage == .unconfirmed }
        CreateProjectSheetTests.press(asking.sheet.cancel)
        #expect(bench.window.attachedSheet == nil && bench.view.newChannel == nil && bench.store.pending.map(\.unattended) == [true])
        let third = try await bench.asked("POST /v1/channels")
        #expect(third.request.body == first.request.body && bench.view.sidebar.rows.map(\.row.name) == ["app", "design", "This Mac"])
        third.answer(try Wire.answer("channel-created", seq: 7) { $0["id"] = Self.made; $0["name"] = "design" })
        await bench.until { bench.store.pending.isEmpty }
        #expect(bench.view.sidebar.rows.map(\.id) == [Wire.channel, Self.made, ChannelsSidebar.thisMac] && bench.view.chosen == Wire.channel)
    }

    @Test func cancelLetsGoOfACreateTheServerRefused() async throws {
        let (bench, asking) = try await Self.asked()
        try Self.type("design", in: asking)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        try await bench.asked("POST /v1/channels").answer(try Wire.answer("refusal-client-id-reused", seq: 3))
        await bench.until { asking.facts.stage != .creating }
        CreateProjectSheetTests.press(asking.sheet.cancel)
        #expect(bench.window.attachedSheet == nil && bench.view.newChannel == nil && bench.store.pending.isEmpty && bench.desk.asked.count == 0)
    }

    /// Once the store no longer asks the server, New Channel, the name and Create are off, the connection's word is said under the
    /// name, and a press sends nothing; a create under way is not said to be, so the sheet can be cancelled.
    @Test func nothingIsSentOnceTheStoreNoLongerAsks() async throws {
        let (bench, asking) = try await Self.asked()
        try Self.type("design", in: asking)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        _ = try await bench.asked("POST /v1/channels")
        bench.store.stop()
        #expect(!bench.view.sidebar.newChannel.isEnabled && asking.facts.stage == .typing && !asking.sheet.confirm.isEnabled && asking.sheet.cancel.isEnabled)
        #expect(asking.sheet.field?.help == "Signed out" && asking.sheet.field?.isEnabled == false)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        CreateProjectSheetTests.press(bench.view.sidebar.newChannel)
        #expect(bench.desk.asked.count == 0 && bench.view.sidebar.rows.map(\.row.name) == ["app", "This Mac"])
        CreateProjectSheetTests.press(asking.sheet.cancel)
        CreateProjectSheetTests.press(bench.view.sidebar.newChannel)
        #expect(bench.view.newChannel == nil && bench.window.attachedSheet == nil)
    }
}
