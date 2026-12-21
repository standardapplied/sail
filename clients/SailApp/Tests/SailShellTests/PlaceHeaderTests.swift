import Foundation
import SailAPI
import SailControls
import SailDesign
@testable import SailShell
import Testing

/// The main surface's header controls as models, with no window: the thread's Files, Terminal and ⋯ (``ThreadActions``) and a
/// channel's members' menu (``ChannelHeader/items(_:adds:)``).
@MainActor
@Suite struct PlaceHeaderTests {
    static let ada = ThreadTask(said: "In progress · Ada", offers: [.moveToReview, .moveToDone, .release])

    static func actions() -> ThreadActions {
        let made = ThreadActions()
        made.drawers = [.terminal, .files]
        made.task = Self.ada
        return made
    }

    /// The owner's Files then Terminal, on and not held; anyone else's thread none.
    @Test func theOwnersFilesAndTerminalAreOffered() {
        let actions = Self.actions()
        #expect(actions.controls.map(\.part) == [.files, .terminal] && actions.controls.allSatisfy { !$0.held && $0.why == nil })
        #expect(ThreadPart.terminal.key == .terminal && ThreadPart.files.key == .files && ThreadPart.conversation.key == nil)
        actions.drawers = []
        #expect(actions.controls.isEmpty)
    }

    /// While Sail does not ask the server both are off, saying why, but one that shows, which is on and closes.
    @Test func notConnectedTurnsThemOffButOneThatShows() {
        let actions = Self.actions()
        let off = ThreadPartsOff.notConnected("Signed out")
        actions.off = off
        #expect(actions.controls.map(\.why) == [off.said(.files), off.said(.terminal)])
        actions.shown = [.files]
        #expect(actions.controls.map(\.held) == [true, false] && actions.controls.map(\.why) == [nil, off.said(.terminal)])
    }

    /// ⋯ is the task's offers in their groups, those taking it away in the danger's ink, then the owner's computer items apart; a
    /// choice is passed on by its row; off with why while a write is under way or it offers nothing; none for a thread not read.
    @Test func moreIsTheTasksOffersThenTheComputers() {
        var tasks: [TaskOffer] = [], computers: [ComputerOffer] = []
        let actions = Self.actions()
        actions.onTask = { tasks.append($0) }
        actions.onComputer = { computers.append($0) }
        actions.task = ThreadTask(said: "In progress · Grace", offers: [.moveToReview, .release, .drop])
        actions.computer = [ComputerItem(.stop)]
        let rows = actions.menu.map { $0 == .separator ? "|" : $0.choice?.id ?? "" }
        #expect(rows == [TaskOffer.moveToReview.id, "|", TaskOffer.release.id, "|", TaskOffer.drop.id, "|", ComputerItem(.stop).id] && actions.moreOff == nil)
        #expect(actions.menu.compactMap(\.choice).filter(\.destructive).map(\.id) == [TaskOffer.drop.id])
        actions.choose(TaskOffer.release.id)
        actions.choose(ComputerItem(.stop).id)
        actions.choose(TaskOffer.claim.id)
        #expect(tasks == [.release] && computers == [.stop], "a row it does not offer does nothing")
        actions.computer = [ComputerItem(.delete, enabled: false)]
        #expect(actions.menu.last?.choice?.offBecause == ComputerOffer.delete.busy)
        actions.choose(ComputerItem(.delete).id)
        #expect(computers == [.stop], "an item off passes nothing on")
        actions.task = ThreadTask(said: "Ready", offers: [.claim], busy: TaskOffer.claim.busy)
        #expect(actions.menu.isEmpty && actions.moreOff == TaskOffer.claim.busy)
        actions.task = ThreadTask(said: "Done", offers: [])
        actions.computer = []
        #expect(actions.menu.isEmpty && actions.moreOff == PlaceWords.nothingToDo)
    }

    /// The members' menu: the people under their head, the person said to be them, then the agents under theirs, then Add people
    /// apart while people can be added.
    @Test func theMembersMenuListsPeopleThenAgentsThenAddPeople() {
        let members = ChannelMembers(people: [.init(name: "Ada", you: true), .init(name: "Grace")], agents: ["Claude, for Ada"])
        let rows = ChannelHeader.items(members, adds: true).map { item -> String in
            switch item {
            case let .head(words): "head \(words)"
            case .separator: "|"
            case let .row(choice): choice.title
            }
        }
        let wanted = ["head \(ChannelWords.people)", PlaceWords.you("Ada"), "Grace", "head \(ChannelWords.agents)", "Claude, for Ada", "|", ChannelWords.addPeople]
        #expect(rows == wanted)
        #expect(ChannelHeader.items(members, adds: false).count == 5 && ChannelHeader.items(.unknown, adds: false).isEmpty)
        #expect(ChannelHeader.items(members, adds: true).last?.choice?.id == ChannelHeader.addPeople)
    }

    /// A thread's members' menu: the people under their head, the person said to be them, each with what their replies are while an
    /// agent takes part; then the agents under theirs, the one working, the one next and each queued said to be. Nothing is said after a name in a thread with no
    /// agent, and a thread with no one read lists nothing.
    @Test func aThreadsMembersMenuListsPeopleThenAgentsWithWhatEachDoes() {
        let members = ThreadMembers(
            people: [.init(name: "Ada", you: true, directs: true), .init(name: "Grace", directs: false)], agents: [.init(name: "Claude Code", state: .working), .init(name: "Codex", state: .next), .init(name: "Antigravity", state: .queued), .init(name: "Gemini")]
        )
        let rows = ThreadHeader.items(members).map { item -> String in
            switch item {
            case let .head(words): "head \(words)"
            case .separator: "|"
            case let .row(choice): [choice.title, choice.detail].compactMap(\.self).joined(separator: ": ")
            }
        }
        #expect(rows == [
            "head \(ChannelWords.people)", "\(PlaceWords.you("Ada")): \(ThreadWords.directs)", "Grace: \(ThreadWords.comments)",
            "head \(ChannelWords.agents)", "Claude Code: \(ThreadWords.working)", "Codex: \(ThreadWords.next)", "Antigravity: \(ThreadWords.queued)", "Gemini",
        ])
        #expect(members.count == 6)
        let alone = ThreadHeader.items(ThreadMembers(people: [.init(name: "Ada", you: true)]))
        #expect(alone.compactMap(\.choice).map(\.detail) == [nil] && alone.count == 2 && ThreadHeader.items(ThreadMembers(people: [])).isEmpty)
    }
}
