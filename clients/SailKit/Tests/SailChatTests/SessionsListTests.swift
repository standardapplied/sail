import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import SailWorkbench
import Testing

@MainActor @Suite struct SessionsListTests {
    static let pier = Place.workspace(project: "harbor", name: "pier")

    static func listing(_ golden: String) throws -> RunnerSessions {
        let exchange = try Exchange(golden)
        return try Endpoint.sessions(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: try exchange.body))
    }

    /// Returns once `chats` holds a listing: the asking has reached the server.
    static func held(_ chats: ChatDesk) async {
        while chats.heldListings < 1 { await Task.yield() }
    }

    @Test func theChatsThatNeedThePersonComeFirstThenWorkingErrorTheRestAndTerminals() throws {
        let list = SessionsList([dock: try Self.listing("workspace-sessions-chats")], for: "uday", whole: true)
        #expect(list.groups.map(\.head) == ["Needs you", "Working", "Error", "Chats", "Terminals"])
        #expect(list.groups.map(\.lines.count) == [1, 1, 1, 2, 1] && list.needsYou == 1 && list.words == nil)
        #expect(list.groups[0].lines.first?.chat?.state == .known(.needsYou) && list.groups[0].lines.first?.spot == "dock · harbor")
        #expect(list.groups[3].lines.map(\.name) == ["hi", "New chat"] && list.groups[4].lines.allSatisfy { $0.chat == nil })
        #expect(list.groups.flatMap(\.lines).allSatisfy { $0.chat?.live != false }, "an ended chat is listed")
    }

    @Test func workspacesAreReadInOrderAndASwitcherTakesOneWorkspacesLines() throws {
        let chats = try Self.listing("workspace-sessions-chats"), terminals = try Self.listing("workspace-sessions")
        let list = SessionsList([Self.pier: terminals, dock: chats], for: "uday", whole: true)
        let last = try #require(list.groups.last)
        #expect(last.head == SessionsList.terminals && last.lines.map(\.place).first == dock && last.lines.map(\.place).last == Self.pier)
        #expect(list.lines(in: Self.pier).count == terminals.live(for: "uday").count && list.lines(in: Self.pier).allSatisfy { $0.place == Self.pier })
        #expect(SessionsList([dock: chats], for: "nobody", whole: true).groups.isEmpty)
    }

    @Test func nothingListedSaysSoAndAFailedListingSaysToTryAgain() throws {
        #expect(SessionsList() == SessionsList() && SessionsList().words == nil && SessionsList().groups.isEmpty)
        #expect(SessionsList([:], for: "uday", whole: true).words == SessionLine.none)
        #expect(SessionsList([:], for: "uday", whole: false).words == SessionsList.unlisted)
        #expect(SessionsList([dock: try Self.listing("workspace-sessions-chats")], for: "uday", whole: false).words == SessionsList.partly)
    }

    @Test func theDeskListsThroughTheServersRoutesAndSaysWhatDidNotAnswer() async throws {
        let chats = try ChatDesk("chat-items"), desk = SessionsDesk()
        chats.lists(["dock", "pier"], failing: ["pier"])
        var told = 0
        desk.onChange = { told += 1 }
        await desk.ask().value
        #expect(desk.list == SessionsList() && told == 0, "a desk with no one signed in asked")
        desk.client = client(chats)
        desk.handle = "uday"
        await desk.ask().value
        #expect(desk.list.groups.map(\.head) == [SessionsList.chats] && desk.list.groups.first?.lines.map(\.id) == chats.chats && desk.list.words == SessionsList.partly && told == 1)
        chats.lists(["dock"])
        await desk.ask().value
        #expect(desk.list.words == nil && told == 2)
    }

    @Test func anAskingOvertakenIsDroppedAndSigningOutEmptiesTheList() async throws {
        let chats = try ChatDesk("chat-items"), desk = SessionsDesk()
        chats.lists(["dock"])
        desk.client = client(chats)
        desk.handle = "uday"
        chats.holdListings()
        let first = desk.ask()
        await Self.held(chats)
        let second = desk.ask()
        await first.value
        await Self.held(chats)
        chats.answerListings()
        await first.value
        await second.value
        #expect(desk.list.groups.first?.lines.map(\.id) == chats.chats)
        chats.holdListings()
        let late = desk.ask()
        await Self.held(chats)
        desk.reset()
        chats.answerListings()
        await late.value
        #expect(desk.list == SessionsList() && desk.client == nil && desk.handle == nil, "a listing asked before Sign Out came back after it")
    }

    @Test func followingAgainAfterItemsCameWhileAwayTakesEachOnce() async throws {
        let chats = try ChatDesk("chat-items"), readers = ChatReaders(pause: Waits().pause)
        let watched = Watched(conversation(chats, chat: five, readers: readers))
        watched.conversation.follow(readers)
        await watched.until { $0.model.last == 5 }
        let rows = watched.conversation.model.rows.count
        watched.conversation.stopFollowing()
        let seq = try chats.append("text", to: five, ["text": "While you were away"])
        watched.conversation.follow(readers)
        watched.conversation.follow(readers)
        await watched.until { $0.model.last == seq }
        #expect(watched.conversation.model.rows.count == rows + 1 && Set(watched.conversation.model.rows.map(\.id)).count == rows + 1)
    }
}
