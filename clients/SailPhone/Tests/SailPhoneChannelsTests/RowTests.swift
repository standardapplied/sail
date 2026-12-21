import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailSession
import Testing
@testable import SailPhoneChannels

struct RowTests {
    private func facts(_ id: String, _ title: String, new: Bool = false, status: StatusGlyph? = nil, children: Int = 0, agent: ProgramMark? = nil) -> ThreadRowFacts {
        ThreadRowFacts(
            key: .thread(id), row: TwoLineRow(title: title, time: "1 h", detail: "Bob: hi", new: new, status: status.map { Status($0, said: "state") }, keepsGlyphSlot: true),
            children: children, agent: agent
        )
    }

    private func rows(_ lines: [ChannelsPanelModel.Line], needing: Set<String> = [], expanded: Set<String> = [], at place: PhoneDestination = .inbox) -> [DrawerRow] {
        DrawerRow.rows(of: lines, needing: needing, expanded: { expanded.contains($0) }, at: place)
    }

    @Test func aChannelsRowCarriesWhatItsHeadSays() {
        let row = ChannelRow(name: "sail", unread: true, agentsPaused: true)
        let mapped = rows([.channel("c", row, open: false)], needing: ["c"], at: .channel("c"))
        #expect(mapped.count == 1 && mapped[0].selected)
        guard case let .channel(name, open, unread, needsYou, paused, pending) = mapped[0].kind else { Issue.record("not a channel"); return }
        #expect(name == "sail" && !open && unread && needsYou && paused && !pending)
    }

    @Test func aChannelShownOpenSaysNothingNeedsYouAtItsHeadBecauseItsThreadsSayIt() {
        let mapped = rows([.channel("c", ChannelRow(name: "sail"), open: true)], needing: ["c"])
        guard case let .channel(_, _, _, needsYou, _, _) = mapped[0].kind else { Issue.record("not a channel"); return }
        #expect(!needsYou)
    }

    @Test func threadsStandAtTheLevelOfTheirNestingAndTheOneOpenIsSelected() {
        let top = facts("t", "Ship"), child = facts("k", "Drive", agent: ProgramMark.of(harness: "claude-code")), grand = facts("g", "Deeper")
        let mapped = rows(
            [.thread(top, channel: "c"), .child(child, channel: "c", parent: "t", level: 2), .child(grand, channel: "c", parent: "k", level: 3)],
            at: .thread("k")
        )
        #expect(mapped.map(\.id) == ["t", "k", "g"])
        #expect(mapped.map(\.selected) == [false, true, false])
        let levels = mapped.compactMap { row -> Int? in if case let .thread(_, level, _, _, _) = row.kind { level } else { nil } }
        #expect(levels == [1, 2, 3])
    }

    @Test func aFoldedThreadHoldingSomethingForThePersonSaysSoAndAnOpenOneDoesNot() {
        let line = ChannelsPanelModel.Line.thread(facts("t", "Ship", children: 2), channel: "c")
        func below(_ row: DrawerRow) -> (expanded: Bool, needs: Bool)? {
            if case let .thread(_, _, _, expanded, needs) = row.kind { (expanded, needs) } else { nil }
        }
        #expect(below(rows([line], needing: ["t"])[0])! == (false, true))
        #expect(below(rows([line], needing: ["t"], expanded: ["t"])[0])! == (true, false))
    }

    @Test func aNoteIsItsOwnRow() {
        let note = ChannelsPanelModel.Note("n", "Show more", press: .more("c"))
        let mapped = rows([.note(note)])
        #expect(mapped[0].id == "n" && mapped[0].kind == .note(note) && !mapped[0].selected)
    }

    @Test func aRowWhoseLineDidNotChangeIsEqualSoItIsNotDrawnAgain() {
        let line = ChannelsPanelModel.Line.thread(facts("t", "Ship"), channel: "c")
        #expect(rows([line]) == rows([line]))
        #expect(rows([line]) != rows([line], at: .thread("t")))
    }

    @Test func aStatesGlyphLeadsARowAndNeedingThePersonIsTheFlareDot() {
        #expect(ThreadMark(facts("t", "a", status: .needsYou)) == .needsYou)
        #expect(ThreadMark(facts("t", "a", status: .working)) == .glyph(.working))
        #expect(ThreadMark(facts("t", "a", status: .done)) == .glyph(.done))
        #expect(ThreadMark(facts("t", "a")) == .idle)
        #expect(ThreadMark.said(facts("t", "a", status: .working)) == "state")
    }

    @Test func anAgentsTagIsItsTwoLettersAndAShellHasNone() {
        #expect(AgentTag.letters(ProgramMark.of(harness: "claude-code")) == "CL")
        #expect(AgentTag.letters(ProgramMark.of(harness: "codex")) == "Cx")
        #expect(AgentTag.letters(ProgramMark.of(harness: "antigravity")) == "AG")
        #expect(AgentTag.letters(.shell) == nil)
        #expect(AgentTag.letters(nil) == nil)
    }
}
