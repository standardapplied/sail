import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailSession
@testable import SailShell
import Testing

/// Add People from the end of a channel's members, over the section's window, which is never ordered in: who can be added read once
/// as it opens and listed by name, the filter, the choice moved by the arrows, the add sent once and the member counted when the
/// server answers, a refusal kept with the person, an add sent again as it was, and nothing sent once the store no longer asks.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct AddPeopleTests {
    static let candidates = "GET /v1/channels/\(Wire.channel)/candidates", add = "POST /v1/channels/\(Wire.channel)/members"
    static let carol = "fde_00000000000000000000000000000003", dave = "fde_00000000000000000000000000000004", amy = "fde_00000000000000000000000000000005"
    static let people: [[String: Any]] = [["id": carol, "name": "Carol", "handle": "cd"], ["id": dave, "name": "dave", "handle": "david"], ["id": amy, "name": "Amy", "handle": "amy"]]

    init() {
        ExitWatch.install()
    }

    /// The section launched with its channel read, Add People chosen among its members, and who can be added asked.
    static func opened() async throws -> (ChannelsViewTests.Bench, AddPeopleSheet, StreamDesk.Asked, StreamDesk.Opened) {
        let bench = try ChannelsViewTests.Bench()
        let stream = try await bench.launch()
        try await bench.answerChannel()
        let members = try #require(bench.view.threads.header?.members)
        #expect(members.adds && members.button.title == "2")
        members.onAddPeople()
        let asking = try #require(bench.view.addPeople)
        #expect(bench.window.attachedSheet === asking.sheet.window)
        return (bench, asking, try await bench.asked(candidates), stream)
    }

    /// As ``opened()``, with Carol, Dave and Amy listed.
    static func listed() async throws -> (ChannelsViewTests.Bench, AddPeopleSheet, StreamDesk.Opened) {
        let (bench, asking, read, stream) = try await opened()
        read.answer(try Wire.answer("channel-candidates", seq: 1) { $0["candidates"] = people })
        await bench.until { asking.facts.place == .rows }
        return (bench, asking, stream)
    }

    static func type(_ words: String, in asking: AddPeopleSheet) throws {
        let field = try #require(asking.sheet.field?.field)
        field.stringValue = words
        asking.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    /// A key given to the filter as its editor gives it: whether the sheet took it.
    static func key(_ selector: Selector, in asking: AddPeopleSheet) throws -> Bool {
        let field = try #require(asking.sheet.field?.field)
        return asking.control(field, textView: NSTextView(), doCommandBy: selector)
    }

    /// The main actor run long enough for a task the store set going to have ended or asked what it asks.
    static func settled() async {
        for _ in 0 ..< 200 { await Task.yield() }
    }

    static func names(_ asking: AddPeopleSheet) -> [String] {
        asking.people.list.entries.compactMap { if case let .item(item) = $0 { item.name } else { nil } }
    }

    static func refusal(_ words: String) throws -> HTTPResponse {
        try Wire.answer("refusal-not-found", seq: 3) { $0["error"] = ["code": "not_found", "field_errors": [], "message": words] }
    }

    @Test func addPeopleEndsTheMembersListOnlyWhileTheyAreKnownAndTheStoreAsks() async throws {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        #expect(bench.view.threads.header?.members.adds == false, "not before the members are read")
        try await bench.answerChannel()
        let members = try #require(bench.view.threads.header?.members)
        let offered = MembersButton.items(members.members, adds: members.adds)
        #expect(members.adds && offered.last == Picker.Item(MenuRow.Content("Add People", lead: .icon(.plus)), divided: true))
        #expect(offered.dropLast() == MembersButton.items(members.members)[...] && MembersButton.items(members.members).allSatisfy { $0.row.title != "Add People" })
        bench.store.stop()
        #expect(!members.adds)
        members.onAddPeople()
        #expect(bench.view.addPeople == nil && bench.window.attachedSheet == nil && bench.desk.asked.count == 0)
    }

    /// Opening asks who can be added once; they are listed by name, one chosen by the arrows from the filter, and added by Return
    /// with one request; the answer ends the sheet and the members count them. Opening it again asks again.
    @Test func whoCanBeAddedIsReadOnceListedByNameAndAddedWithOneRequest() async throws {
        let (bench, asking, read, _) = try await Self.opened()
        let sheet = asking.sheet, field = try #require(sheet.field)
        #expect(asking.facts.place == .reading && !asking.people.spinner.isHidden && !sheet.confirm.isEnabled && sheet.cancel.isEnabled && field.isEnabled)
        try #require(bench.view.threads.header?.members).onAddPeople()
        read.answer(try Wire.answer("channel-candidates", seq: 1) { $0["candidates"] = Self.people })
        await bench.until { asking.facts.place == .rows }
        #expect(Self.names(asking) == ["Amy", "Carol", "dave"] && asking.people.spinner.isHidden && asking.people.state == nil && !sheet.confirm.isEnabled)
        #expect(bench.desk.asked.count == 0, "opened with one read")
        try Self.type("zz", in: asking)
        #expect(Self.names(asking).isEmpty && asking.people.state?.title.stringValue == "No one matches." && !sheet.confirm.isEnabled)
        try Self.type("DAV", in: asking)
        #expect(Self.names(asking) == ["dave"] && asking.people.state == nil)
        try Self.type("", in: asking)
        #expect(try Self.key(#selector(NSResponder.moveDown(_:)), in: asking) && asking.people.chosen == Self.amy && sheet.confirm.isEnabled)
        #expect(try Self.key(#selector(NSResponder.moveDown(_:)), in: asking) && asking.people.chosen == Self.carol)
        #expect(try Self.key(#selector(NSResponder.moveUp(_:)), in: asking) && asking.people.chosen == Self.amy)
        #expect(try Self.key(#selector(NSResponder.moveUp(_:)), in: asking) && asking.people.chosen == Self.amy, "the choice stops at the first")
        asking.people.list.choose(Self.carol)
        #expect(!(try Self.key(#selector(NSResponder.moveLeft(_:)), in: asking)))
        #expect(try Self.key(#selector(NSResponder.insertNewline(_:)), in: asking))
        let add = try await bench.asked(Self.add)
        #expect(try JSONSerialization.jsonObject(with: add.request.body ?? Data()) as? [String: String] == ["id": Self.carol])
        #expect(asking.facts.stage == .adding && !field.isEnabled && !asking.people.list.isEnabled && !sheet.cancel.isEnabled && sheet.confirm.busyWord == "Adding")
        #expect(try Self.key(#selector(NSResponder.cancelOperation(_:)), in: asking))
        #expect(try Self.key(#selector(NSResponder.insertNewline(_:)), in: asking))
        #expect(bench.window.attachedSheet === sheet.window && bench.desk.asked.count == 0, "Esc ended it, or Return added twice, while the add was under way")
        add.answer(try Wire.answer("channel-member-added", seq: 5) { $0["id"] = Self.carol; $0["name"] = "Carol" })
        await bench.until { bench.view.addPeople == nil }
        #expect(bench.window.attachedSheet == nil && bench.store.pending.isEmpty && bench.store.candidates == nil)
        #expect(bench.view.threads.header?.members.button.title == "3" && bench.view.threads.header?.members.members.people.map(\.name).contains("Carol") == true)
        #expect(bench.desk.asked.count == 0, "added with one request")
        try #require(bench.view.threads.header?.members).onAddPeople()
        let again = try #require(bench.view.addPeople)
        try await bench.asked(Self.candidates).answer(try Wire.answer("channel-candidates", seq: 5) { $0["candidates"] = Self.people })
        await bench.until { again.facts.place == .rows }
        #expect(Self.names(again) == ["Amy", "dave"] && bench.desk.asked.count == 0, "opened again with one read; the member is listed no more")
    }

    @Test func noOneLeftToAddIsSaidAndSoIsSomeoneWhoJoinsMeanwhile() async throws {
        let (bench, asking, read, stream) = try await Self.opened()
        read.answer(try Wire.answer("channel-candidates", seq: 1) { $0["candidates"] = [Self.people[0]] })
        await bench.until { asking.facts.place == .rows }
        asking.people.list.choose(Self.carol)
        #expect(asking.sheet.confirm.isEnabled)
        stream.write(try Wire.frame("member-added", id: 4) { $0["object"] = ["channel_id": Wire.channel, "id": Self.carol, "kind": "person", "left": false, "name": "Carol"] })
        await bench.until { asking.facts.place != .rows }
        #expect(asking.people.state?.title.stringValue == "Everyone is already here." && asking.people.chosen == nil && !asking.sheet.confirm.isEnabled)
        #expect(try Self.key(#selector(NSResponder.insertNewline(_:)), in: asking) && bench.desk.asked.count == 0)
    }

    /// A refusal is said under the filter, the person still chosen; Add again sends the same request; another person is a new add,
    /// the refused one let go.
    @Test func aRefusalKeepsTheSheetAndThePersonAndIsSentAgainAsItWas() async throws {
        let (bench, asking, _) = try await Self.listed()
        asking.people.list.choose(Self.carol)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let first = try await bench.asked(Self.add)
        first.answer(try Self.refusal("Channel members must not exceed 1000 active members."))
        await bench.until { asking.facts.stage != .adding }
        let field = try #require(asking.sheet.field)
        #expect(bench.window.attachedSheet === asking.sheet.window && asking.people.chosen == Self.carol)
        #expect(asking.sheet.said == Sheet.Said(error: "Channel members must not exceed 1000 active members.") && field.isEnabled && asking.sheet.confirm.isEnabled && asking.sheet.cancel.isEnabled)
        #expect(bench.view.threads.header?.members.button.title == "2")
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let again = try await bench.asked(Self.add)
        #expect(again.request.body == first.request.body && bench.store.pending.count == 1)
        again.answer(try Self.refusal("Channel members must not exceed 1000 active members."))
        await bench.until { asking.facts.stage != .adding }
        asking.people.list.choose(Self.amy)
        #expect(asking.sheet.said == Sheet.Said() && asking.facts.stage == .choosing)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let other = try await bench.asked(Self.add)
        #expect(try JSONSerialization.jsonObject(with: other.request.body ?? Data()) as? [String: String] == ["id": Self.amy] && bench.store.pending.map(\.text) == [Self.amy])
        other.answer(try Self.refusal("Channel not found."))
        await bench.until { asking.facts.stage != .adding }
        CreateProjectSheetTests.press(asking.sheet.cancel)
        #expect(bench.window.attachedSheet == nil && bench.view.addPeople == nil && bench.store.pending.isEmpty && bench.desk.asked.count == 0)
    }

    /// An answer that never came may follow a member the server made: the choice is locked and Add asks again as it was. A refusal
    /// of that later send says only that it made nothing: the first is still not known, and said so. Cancel lets the add go, and
    /// nothing more is sent for it.
    @Test func anAddNotKnownLocksTheChoiceIsAskedAgainOnlyByAddAndLetGoByCancel() async throws {
        let (bench, asking, _) = try await Self.listed()
        asking.people.list.choose(Self.carol)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let first = try await bench.asked(Self.add)
        first.reply(.failure(.unreachable("gone")))
        await bench.until { asking.facts.stage != .adding }
        let field = try #require(asking.sheet.field)
        #expect(asking.facts.stage == .unconfirmed && !field.isEnabled && !asking.people.list.isEnabled)
        #expect(asking.sheet.said == Sheet.Said(error: "Not known whether they were added.", remedy: "Add asks again.") && asking.sheet.confirm.isEnabled && asking.sheet.cancel.isEnabled)
        #expect(try Self.key(#selector(NSResponder.moveDown(_:)), in: asking) && asking.people.chosen == Self.carol, "the choice is locked")
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let again = try await bench.asked(Self.add)
        #expect(again.request.body == first.request.body)
        again.answer(try Self.refusal("Channel members must not exceed 1000 active members."))
        await bench.until { asking.facts.stage != .adding }
        #expect(asking.sheet.said == Sheet.Said(error: "Channel members must not exceed 1000 active members.", remedy: "Not known whether an earlier try added them."))
        CreateProjectSheetTests.press(asking.sheet.confirm)
        try await bench.asked(Self.add).reply(.failure(.unexpected(route: Self.add, status: 502)))
        await bench.until { asking.facts.stage == .unconfirmed }
        CreateProjectSheetTests.press(asking.sheet.cancel)
        #expect(bench.window.attachedSheet == nil && bench.view.addPeople == nil && bench.store.pending.isEmpty)
        await Self.settled()
        #expect(bench.view.threads.header?.members.button.title == "2" && bench.desk.asked.count == 0, "let go, it is never sent again")
    }

    /// The members say an add not known was made: the sheet ends as on an answer, the person counted, and nothing more is sent.
    @Test func anAddNotKnownEndsTheSheetOnceTheMembersHoldThePerson() async throws {
        let (bench, asking, stream) = try await Self.listed()
        asking.people.list.choose(Self.carol)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        try await bench.asked(Self.add).reply(.failure(.unreachable("gone")))
        await bench.until { asking.facts.stage == .unconfirmed }
        stream.write(try Wire.frame("member-added", id: 4) { $0["object"] = ["channel_id": Wire.channel, "id": Self.carol, "kind": "person", "left": false, "name": "Carol"] })
        await bench.until { bench.view.addPeople == nil }
        #expect(bench.window.attachedSheet == nil && bench.store.pending.isEmpty && bench.view.threads.header?.members.button.title == "3")
        await Self.settled()
        #expect(bench.desk.asked.count == 0)
    }

    /// Withdrawn while its add is under way, the sheet leaves nothing of it in the store, whatever then comes of the add.
    @Test func withdrawnMidAddItLeavesNothingBehind() async throws {
        let (bench, asking, stream) = try await Self.listed()
        asking.people.list.choose(Self.carol)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        let add = try await bench.asked(Self.add)
        stream.write(try Wire.frame("channel-removed", id: 4))
        await bench.until { bench.view.addPeople == nil }
        #expect(bench.store.pending.isEmpty)
        add.reply(.failure(.unreachable("gone")))
        await Self.settled()
        #expect(bench.store.pending.isEmpty && bench.desk.asked.count == 0)
    }

    @Test func aReadThatFailedSaysWhyAndTryAgainAsksAgain() async throws {
        let (bench, asking, read, _) = try await Self.opened()
        read.reply(.failure(.unreachable("gone")))
        await bench.until { asking.facts.place != .reading }
        let state = try #require(asking.people.state)
        #expect(state.title.stringValue == "Sail can’t list who can be added" && state.body.stringValue == "Sail could not reach the control plane: gone" && state.actions.map(\.title) == ["Try Again"])
        #expect(!asking.sheet.confirm.isEnabled && asking.people.spinner.isHidden)
        CreateProjectSheetTests.press(try #require(state.actions.first))
        #expect(asking.facts.place == .reading && asking.people.state == nil)
        try await bench.asked(Self.candidates).answer(try Wire.answer("channel-candidates", seq: 1) { $0["candidates"] = Self.people })
        await bench.until { asking.facts.place == .rows }
        #expect(Self.names(asking) == ["Amy", "Carol", "dave"])
    }

    /// The server's refusal of the read (a credential that writes nothing) is said in its words.
    @Test func aReadTheServerRefusesIsSaidInItsWords() async throws {
        let (bench, asking, read, _) = try await Self.opened()
        read.answer(try Self.refusal("This credential is read-only."))
        await bench.until { asking.facts.place != .reading }
        #expect(try #require(asking.people.state).body.stringValue == "This credential is read-only." && !asking.sheet.confirm.isEnabled)
    }

    /// Once the store no longer asks the server, the filter, the list and Add are off, the connection's word is said under the
    /// filter, and a press sends nothing; an add under way is not said to be, so the sheet can be cancelled, which sends nothing.
    @Test func nothingIsSentOnceTheStoreNoLongerAsks() async throws {
        let (bench, asking, _) = try await Self.listed()
        asking.people.list.choose(Self.carol)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        _ = try await bench.asked(Self.add)
        bench.store.stop()
        #expect(asking.facts.stage == .choosing && !asking.sheet.confirm.isEnabled && asking.sheet.cancel.isEnabled && !asking.people.list.isEnabled)
        #expect(asking.sheet.said == Sheet.Said(help: "Signed out") && asking.sheet.field?.isEnabled == false)
        CreateProjectSheetTests.press(asking.sheet.confirm)
        #expect(try Self.key(#selector(NSResponder.insertNewline(_:)), in: asking))
        CreateProjectSheetTests.press(asking.sheet.cancel)
        #expect(bench.view.addPeople == nil && bench.window.attachedSheet == nil && bench.desk.asked.count == 0)
    }

    /// The sheet is its channel's: it ends when that channel is no longer the one shown.
    @Test func itEndsWhenItsChannelIsNoLongerShown() async throws {
        let (bench, asking, stream) = try await Self.listed()
        stream.write(try Wire.frame("channel-removed", id: 4))
        await bench.until { bench.view.addPeople == nil }
        #expect(bench.window.attachedSheet == nil && bench.store.candidates == nil && asking.sheet.window.sheetParent == nil)
    }

    @Test func escapeInTheFilterCancelsAndLetsGoOfWhoCouldBeAdded() async throws {
        let (bench, asking, _) = try await Self.listed()
        #expect(bench.store.candidates != nil)
        #expect(try Self.key(#selector(NSResponder.cancelOperation(_:)), in: asking))
        #expect(bench.window.attachedSheet == nil && bench.view.addPeople == nil && bench.store.candidates == nil && bench.desk.asked.count == 0)
    }
}
