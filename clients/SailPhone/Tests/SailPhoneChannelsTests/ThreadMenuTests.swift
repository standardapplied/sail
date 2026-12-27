import SailAPI
import SailDesign
import SailPanels
import Testing
@testable import SailPhoneChannels

/// A thread's menu card as the screen holds it: its head; Rename where offered and Mark done, Reopen once done; the thread's own group
/// under its head (Computer while it has one, Artifacts counted once all read, People and agents counted), and the board's offers.
struct ThreadMenuTests {
    private let running = ChannelThread.Computer(kind: .known(.workspace), state: .known(.running))
    private let none = ChannelThread.Computer(kind: .known(.none), state: .known(.none))

    @Test func theCardSaysWhatBelongsToTheThread() {
        let facts = ThreadMenuFacts(
            title: "Hello world artifact", place: "# stead", starter: nil, renames: true, done: false, computer: running, artifacts: 2, people: 3, offers: []
        )
        #expect(facts.title == "Hello world artifact" && facts.detail == "# stead · started by you")
        #expect(facts.actions.map(\.title) == ["Rename", "Mark done"] && facts.actions.map(\.symbol) == [.pencil, .done])
        #expect(facts.heads == ["This thread's"])
        #expect(facts.groups.map { $0.map(\.title) } == [["Computer", "Artifacts", "People and agents"]])
        #expect(facts.groups.first?.map(\.value) == ["Running", "2", "3"])
        #expect(facts.groups.first?.allSatisfy(\.goes) == true)
    }

    @Test func aRowWithNothingToSayDrawsNoValueAndAThreadWithNoComputerStillReachesItsPage() {
        let facts = ThreadMenuFacts(title: "T", place: "# app", starter: "Ada Lovelace", renames: false, done: true, computer: none, artifacts: nil, people: 0, offers: [])
        #expect(facts.detail == "# app · started by Ada Lovelace")
        #expect(facts.actions.map(\.title) == ["Reopen"])
        #expect(facts.groups.map { $0.map(\.id) } == [["computer", "artifacts", "people"]])
        #expect(facts.groups.first?.map(\.value) == [nil, nil, nil], "no computer: its row stands with no word")
        let stopped = ChannelThread.Computer(kind: .known(.workspace), state: .known(.stopped))
        #expect(ThreadMenuFacts.word(stopped) == "Stopped" && ThreadMenuFacts.word(none) == nil)
    }

    @Test func theBoardsOffersStandInAGroupOfTheirOwn() {
        let facts = ThreadMenuFacts(title: "T", place: nil, starter: nil, renames: true, done: false, computer: nil, artifacts: 0, people: 1, offers: [.addToBoard])
        #expect(facts.detail == "started by you")
        #expect(facts.groups.count == 2 && facts.groups.last?.map(\.id) == [ThreadMenuFacts.id(of: .addToBoard)])
    }
}
