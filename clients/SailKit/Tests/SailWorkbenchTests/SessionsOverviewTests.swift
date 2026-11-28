#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import SailAPI
import SailWorkbench
import Testing

/// Show All Sessions' model: frame 3a's eight sessions ordered by attention, the filter, the
/// grid's keys, and a seeded walk over any cards and any keys.
@Suite(.timeLimit(.minutes(1))) struct SessionsOverviewTests {
    static let dock = Place.workspace(project: "harbor", name: "dock")
    static let pier = Place.workspace(project: "harbor", name: "pier")
    static let claude = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default")
    static let room = CGSize(width: 1001, height: 601)
    static let least = CGSize(width: 110, height: 70)
    static let tideEnded = Date(timeIntervalSince1970: 1_794_960_000 + 38520)

    /// A bound chat in `place` titled `title`, standing at `state`, as a last tab.
    @discardableResult
    static func chat(_ bench: inout Workbench, _ title: String, in place: Place, _ state: ChatState, id: String) -> PaneID {
        let pane = bench.newChat(in: place, agent: claude)
        bench.bind(pane, to: id)
        bench.setChatTitle(title, of: pane)
        bench.setChatState(.known(state), of: pane)
        return pane
    }

    /// Frame 3a's eight, in a strip order that is not the drawn one; the rest last used shell,
    /// then Claude Code, then This Mac; the needs-you Berth chat in front.
    struct Harbor {
        var bench = Workbench()
        let berth, tidy, berths, pierTest, shell, agent, mac, tide: PaneID

        init() {
            mac = bench.newTab(session: "mac-1", place: .thisMac(folder: "/Users/mara"))
            tide = SessionsOverviewTests.chat(&bench, "Fix the tide table rounding", in: dock, .ended, id: "chat-tide")
            pierTest = SessionsOverviewTests.chat(&bench, "Why does PierTest time out on CI", in: pier, .working, id: "chat-pier")
            berth = SessionsOverviewTests.chat(&bench, "Berth sizes in berth.md look out of date", in: dock, .needsYou, id: "chat-berth")
            shell = bench.newTab(session: "app-shell", place: dock)
            berths = SessionsOverviewTests.chat(&bench, "Add the new berths at pier 4", in: dock, .yourTurn, id: "chat-berths")
            tidy = SessionsOverviewTests.chat(&bench, "Tidy the welcome page copy", in: pier, .needsYou, id: "chat-tidy")
            agent = bench.newTab(session: "app-agent", place: pier, agent: claude)
            for pane in [mac, agent, shell, berth] { bench.focus(pane) }
        }

        var ended: [PaneID: Date] {
            [tide: tideEnded]
        }

        var drawn: [PaneID] {
            [berth, tidy, berths, pierTest, shell, agent, mac, tide]
        }

        func overview(fitting: Int = 4) -> SessionsOverview {
            SessionsOverview(bench, ended: ended, fitting: fitting)
        }
    }

    static func panes(_ overview: SessionsOverview) -> [PaneID] {
        overview.shown.map(\.pane)
    }

    /// Scenario 1: 3a's eight in the drawn order, the first chosen, each card naming its title,
    /// workspace, form and mark, and the header's count, needs-you and order words.
    @Test func frame3aIsDrawnInItsOrder() throws {
        let harbor = Harbor()
        let overview = harbor.overview()
        #expect(Self.panes(overview) == harbor.drawn)
        #expect(overview.chosen == harbor.berth)
        #expect(overview.shown.map(\.title) == [
            "Berth sizes in berth.md look out of date", "Tidy the welcome page copy", "Add the new berths at pier 4",
            "Why does PierTest time out on CI", "harbor · dock", "Claude Code · pier", "This Mac", "Fix the tide table rounding",
        ])
        #expect(overview.shown.map(\.workspace) == [
            "harbor · dock", "harbor · pier", "harbor · dock", "harbor · pier", "harbor · dock", "harbor · pier", "This Mac", "harbor · dock",
        ])
        #expect(overview.shown.map(\.form) == [.chat, .chat, .chat, .chat, .terminal, .terminal, .terminal, .chat])
        #expect(overview.shown.map(\.mark) == [.needsYou, .needsYou, .none, .working, .none, .none, .none, .ended])
        #expect(overview.header == SessionsOverview.Header(count: "8 sessions", needYou: "2 need you", order: "needs you, your turn, working, then last used"))
    }

    /// What each card says after its workspace: its state's word, an ended one its end time, the
    /// rest nothing.
    @Test func aCardSaysItsStateAndAnEndedOneWhenItEnded() throws {
        let harbor = Harbor()
        let london = Locale(identifier: "en_GB")
        let utc = try #require(TimeZone(identifier: "UTC"))
        let words = harbor.overview().shown.map { $0.state(locale: london, timeZone: utc) }
        #expect(words == ["Needs you", "Needs you", "Your turn", "Working", nil, nil, nil, "Ended 10:42"])
        var bench = harbor.bench
        bench.setChatState(.known(.error), of: harbor.pierTest)
        let untimed = SessionsOverview(bench, ended: [:])
        #expect(untimed.shown.first { $0.pane == harbor.pierTest }?.state(locale: london, timeZone: utc) == "Error")
        #expect(untimed.shown.first { $0.pane == harbor.tide }?.state(locale: london, timeZone: utc) == "Ended")
    }

    /// Invariant 1: a card per pane, not per tab; the tab's focused pane takes the tab's title, the
    /// shell beside it its own; a new chat is a card.
    @Test func aTabOfAChatAndAShellIsTwoCardsAndANewChatIsOne() throws {
        var bench = Workbench()
        let chat = Self.chat(&bench, "Add the new berths at pier 4", in: Self.dock, .idle, id: "chat-1")
        let split = bench.split(.sideBySide, session: "app-beside", place: Self.dock, in: Self.room, minimum: Self.least, scale: 2)
        let shell = try #require(split)
        bench.focus(chat)
        let draft = bench.newChat(in: Self.pier, agent: Self.claude)
        let overview = SessionsOverview(bench, ended: [:])
        #expect(Set(Self.panes(overview)) == [chat, shell, draft])
        let byPane = Dictionary(uniqueKeysWithValues: overview.shown.map { ($0.pane, $0) })
        #expect(byPane[chat]?.title == "Add the new berths at pier 4" && byPane[shell]?.title == "harbor · dock")
        #expect(byPane[chat]?.tab == byPane[shell]?.tab)
        #expect(byPane[draft]?.title == "New chat")
        #expect(byPane[draft]?.form == .newChat && byPane[draft]?.workspace == "harbor · pier")
        #expect(overview.header.count == "3 sessions" && overview.header.needYou == nil)
    }

    /// Invariant 2 where it differs from the strip's mark: a turn, seen or not, before an error, though
    /// a tab's mark puts error above an unseen turn; a seen turn, which marks nothing, still counts.
    @Test func yourTurnComesBeforeErrorAndASeenTurnCounts() {
        var bench = Workbench()
        let failed = Self.chat(&bench, "a", in: Self.dock, .error, id: "chat-a")
        let unseen = Self.chat(&bench, "b", in: Self.dock, .working, id: "chat-b")
        let seen = Self.chat(&bench, "c", in: Self.dock, .yourTurn, id: "chat-c")
        bench.setChatState(.known(.yourTurn), of: unseen)
        let idle = Self.chat(&bench, "d", in: Self.dock, .idle, id: "chat-d")
        let overview = SessionsOverview(bench, ended: [:])
        #expect(bench.panes[unseen]?.mark == .unseenTurn && bench.panes[seen]?.mark == TabMark.none && bench.panes[failed]?.mark == .error)
        #expect(Self.panes(overview) == [unseen, seen, failed, idle])
        #expect(overview.header.order == "your turn, error, then last used")
    }

    /// Invariant 2: the rest by when each was last focused, newest first, a state this app does
    /// not know among them; ended last, newest ended first, one with no end time after.
    @Test func theRestGoByLastUseAndTheEndedLastNewestFirst() {
        var bench = Workbench()
        let older = bench.newTab(session: "app-1", place: Self.dock)
        let unknown = Self.chat(&bench, "u", in: Self.dock, .idle, id: "chat-u")
        bench.setChatState(.unknown("thinking"), of: unknown)
        let exited = bench.newTab(session: "app-2", place: Self.dock)
        let ended = Self.chat(&bench, "e", in: Self.dock, .ended, id: "chat-e")
        let untimed = Self.chat(&bench, "f", in: Self.dock, .ended, id: "chat-f")
        let newer = bench.newTab(session: "app-3", place: Self.dock)
        bench.focus(older)
        let at = Date(timeIntervalSince1970: 1_795_000_000)
        let overview = SessionsOverview(bench, ended: [exited: at, ended: at.addingTimeInterval(60)])
        #expect(Self.panes(overview) == [older, newer, unknown, ended, exited, untimed])
        #expect(overview.header.order == nil)
        bench.focus(unknown)
        #expect(Self.panes(SessionsOverview(bench, ended: [exited: at, ended: at.addingTimeInterval(60)])).prefix(3) == [unknown, older, newer])
    }

    /// A pane comes to front only when it is focused: focusing a tab's other pane from another tab
    /// dates that pane alone, never the one its tab focused before.
    @Test func focusingAnotherTabsPaneDatesThatPaneAlone() throws {
        var bench = Workbench()
        let used = bench.newTab(session: "app-a", place: Self.dock)
        let split = bench.split(.sideBySide, session: "app-b", place: Self.dock, in: Self.room, minimum: Self.least, scale: 2)
        let beside = try #require(split)
        bench.focus(used)
        let one = bench.newTab(session: "app-u", place: Self.dock)
        let other = bench.newTab(session: "app-v", place: Self.dock)
        bench.focus(one)
        bench.focus(beside)
        #expect(Self.panes(SessionsOverview(bench, ended: [:])) == [beside, one, other, used])
    }

    /// Scenario 2: "dock" leaves four, the first chosen; case, diacritics, the names' "·" and runs of
    /// spaces are ignored; Backspace to empty chooses again the card chosen before.
    @Test func typingFiltersByTitleAndWorkspace() {
        let harbor = Harbor()
        var overview = harbor.overview()
        overview.press(.right)
        overview.press(.right)
        #expect(overview.chosen == harbor.berths)
        overview.filter("d")
        overview.filter("dock")
        #expect(Self.panes(overview) == [harbor.berth, harbor.berths, harbor.shell, harbor.tide])
        #expect(overview.chosen == harbor.berth)
        #expect(overview.header == SessionsOverview.Header(count: "4 of 8", needYou: nil, order: nil, match: "match “dock”"))
        overview.press(.right)
        overview.filter(" DÖCK ")
        #expect(Self.panes(overview) == [harbor.berth, harbor.berths, harbor.shell, harbor.tide])
        overview.filter("tidé")
        #expect(Self.panes(overview) == [harbor.tide] && overview.header.count == "1 of 8" && overview.header.match == "matches “tidé”")
        overview.filter("harbor  dock")
        #expect(Self.panes(overview) == [harbor.berth, harbor.berths, harbor.shell, harbor.tide] && overview.header.match == "match “harbor dock”")
        overview.filter("code · PIER")
        #expect(Self.panes(overview) == [harbor.agent])
        overview.filter(" · ")
        #expect(Self.panes(overview) == harbor.drawn && overview.header.count == "8 sessions")
        overview.filter("")
        #expect(Self.panes(overview) == harbor.drawn)
        #expect(overview.chosen == harbor.berths)
        #expect(overview.header.count == "8 sessions")
    }

    /// Invariant 4: no match says so, chooses nothing, and Return opens nothing; a session's id,
    /// shown nowhere, matches nothing.
    @Test func noMatchSaysSoAndReturnOpensNothing() {
        let harbor = Harbor()
        var overview = harbor.overview()
        overview.filter("app-shell")
        #expect(overview.shown.isEmpty && overview.chosen == nil)
        #expect(overview.header == SessionsOverview.Header(count: nil, needYou: nil, order: nil, match: "No session matches “app-shell”"))
        #expect(overview.press(.open) == nil && overview.press(.end) == nil)
        overview.press(.right)
        overview.press(.down)
        #expect(overview.chosen == nil)
        #expect(overview.press(.back) == .back(harbor.berth))
        overview.filter("chat-tide")
        #expect(overview.shown.isEmpty)
    }

    /// Scenario 3: → from the last of a row is the next row's first, ← back; at the very ends
    /// nothing moves.
    @Test func rightFromTheLastOfARowIsTheNextRowsFirst() {
        let harbor = Harbor()
        var overview = harbor.overview()
        overview.press(.left)
        #expect(overview.chosen == harbor.berth)
        for _ in 0 ..< 3 { overview.press(.right) }
        #expect(overview.chosen == harbor.pierTest)
        overview.press(.right)
        #expect(overview.chosen == harbor.shell)
        overview.press(.left)
        #expect(overview.chosen == harbor.pierTest)
        for _ in 0 ..< 9 { overview.press(.right) }
        #expect(overview.chosen == harbor.tide)
    }

    /// Scenario 4: ↓ and ↑ move by a row in the column, and stop at the edges: ↓ on the last row
    /// and ↑ on the first stay; ↓ into a short last row goes to its last card.
    @Test func upAndDownMoveByARowAndStopAtTheEdges() {
        let harbor = Harbor()
        var overview = harbor.overview()
        overview.press(.up)
        #expect(overview.chosen == harbor.berth)
        overview.press(.right)
        overview.press(.down)
        #expect(overview.chosen == harbor.agent)
        overview.press(.down)
        #expect(overview.chosen == harbor.agent)
        overview.press(.up)
        #expect(overview.chosen == harbor.tidy)
        var three = harbor.overview(fitting: 3)
        #expect(three.columns == 3)
        for _ in 0 ..< 5 { three.press(.right) }
        three.press(.down)
        #expect(three.chosen == harbor.tide)
        three.press(.down)
        #expect(three.chosen == harbor.tide)
        three.press(.up)
        #expect(three.chosen == harbor.shell)
        three.press(.up)
        #expect(three.chosen == harbor.tidy)
    }

    /// Scenario 5: a chat that turns needs you while another card is chosen moves among the
    /// needs-you cards; the chosen card stays chosen at its new place.
    @Test func aCardThatTurnsNeedsYouMovesFirstAndTheChosenStaysChosen() {
        var harbor = Harbor()
        var overview = harbor.overview()
        overview.press(.right)
        overview.press(.right)
        #expect(overview.chosen == harbor.berths)
        harbor.bench.setChatState(.known(.needsYou), of: harbor.pierTest)
        overview.refresh(harbor.bench, ended: harbor.ended)
        #expect(Self.panes(overview) == [harbor.pierTest, harbor.berth, harbor.tidy, harbor.berths, harbor.shell, harbor.agent, harbor.mac, harbor.tide])
        #expect(overview.chosen == harbor.berths)
        #expect(overview.header.needYou == "3 need you" && overview.header.order == "needs you, your turn, then last used")
        overview.filter("pier")
        harbor.bench.setChatState(.known(.working), of: harbor.tidy)
        overview.refresh(harbor.bench, ended: harbor.ended)
        #expect(Self.panes(overview) == [harbor.pierTest, harbor.berths, harbor.tidy, harbor.agent])
        #expect(overview.chosen == harbor.pierTest)
    }

    /// Scenario 6 and invariant 5: four columns where four fit, fewer as the window narrows, and
    /// three larger cards for three sessions or fewer.
    @Test func threeChatsAreThreeLargerColumns() {
        var bench = Workbench()
        Self.chat(&bench, "Add the new berths at pier 4", in: Self.dock, .yourTurn, id: "chat-1")
        Self.chat(&bench, "Update the ferry times on the welcome page", in: Self.pier, .working, id: "chat-2")
        Self.chat(&bench, "Draft the summer opening hours", in: Self.dock, .idle, id: "chat-3")
        var overview = SessionsOverview(bench, ended: [:])
        #expect(overview.columns == 3 && overview.large)
        #expect(overview.header == SessionsOverview.Header(count: "3 sessions", needYou: nil, order: "your turn, working, then last used"))
        overview.fit(2)
        #expect(overview.columns == 2 && overview.large)
        overview.fit(0)
        #expect(overview.columns == 1)
        #expect(SessionsOverview(bench, ended: [:], fitting: 0).columns == 1)
        let harbor = Harbor()
        #expect(harbor.overview().columns == 4 && !harbor.overview().large)
        #expect(harbor.overview(fitting: 6).columns == 4 && harbor.overview(fitting: 1).columns == 1)
        var filtered = harbor.overview()
        filtered.filter("tidy")
        #expect(filtered.columns == 4 && !filtered.large)
    }

    /// Scenario 7: Escape gives back the pane in front before, after any moves and filters;
    /// focusing it leaves the workbench's tab and pane as they were.
    @Test func escapeGivesBackThePaneInFront() throws {
        let harbor = Harbor()
        var overview = harbor.overview()
        overview.press(.down)
        overview.filter("pier")
        overview.press(.right)
        let back = overview.press(.back)
        #expect(back == .back(harbor.berth))
        var bench = harbor.bench
        guard case let .back(pane?)? = back else { return }
        bench.focus(pane)
        #expect(bench.selectedTab?.id == harbor.bench.selectedTab?.id && bench.focusedPane?.id == harbor.bench.focusedPane?.id)
    }

    /// Escape with the pane in front gone gives back nothing: the workbench's own choice stands.
    @Test func escapeAfterThePaneInFrontEndedGivesBackNothing() {
        var harbor = Harbor()
        var overview = harbor.overview()
        #expect(overview.press(.end) == .end(harbor.berth))
        harbor.bench.close(harbor.berth)
        overview.refresh(harbor.bench, ended: harbor.ended)
        #expect(overview.press(.back) == .back(nil))
    }

    /// Return opens the chosen card's pane: focused, its tab selected, a shell beside a chat too.
    @Test func returnOpensTheChosenPaneInItsTab() throws {
        var bench = Workbench()
        let chat = Self.chat(&bench, "Add the new berths at pier 4", in: Self.dock, .working, id: "chat-1")
        let split = bench.split(.sideBySide, session: "app-beside", place: Self.dock, in: Self.room, minimum: Self.least, scale: 2)
        let shell = try #require(split)
        bench.focus(chat)
        let mac = bench.newTab(session: "mac-1", place: .thisMac(folder: "/"))
        var overview = SessionsOverview(bench, ended: [:])
        #expect(Self.panes(overview) == [chat, mac, shell])
        overview.press(.right)
        overview.press(.right)
        let opened = overview.press(.open)
        #expect(opened == .open(shell))
        bench.focus(shell)
        #expect(bench.selectedTab?.id == bench.tab(holding: chat)?.id && bench.focusedPane?.id == shell)
        #expect(bench.selectedTab?.id != bench.tab(holding: mac)?.id)
    }

    /// Scenario 8: ⌘W on the ended card asks to end it; once it goes, the card now last is
    /// chosen; ⌘W in the middle chooses the card after it.
    @Test func commandWOnACardEndsItAndTheNextIsChosen() {
        var harbor = Harbor()
        var overview = harbor.overview()
        for _ in 0 ..< 7 { overview.press(.right) }
        #expect(overview.press(.end) == .end(harbor.tide))
        harbor.bench.close(harbor.tide)
        overview.refresh(harbor.bench, ended: [:])
        #expect(!Self.panes(overview).contains(harbor.tide) && overview.chosen == harbor.mac)
        overview.press(.left)
        #expect(overview.press(.end) == .end(harbor.agent))
        harbor.bench.close(harbor.agent)
        overview.refresh(harbor.bench, ended: [:])
        #expect(overview.chosen == harbor.mac && overview.header.count == "6 sessions")
        for pane in Self.panes(overview) { harbor.bench.close(pane) }
        overview.refresh(harbor.bench, ended: [:])
        #expect(overview.shown.isEmpty && overview.chosen == nil && overview.header.count == "No sessions")
    }

    /// A session ended elsewhere greys in place: its card goes last; one that is adopted appears.
    @Test func aSessionEndedOrAdoptedWhileShownIsFollowed() {
        var harbor = Harbor()
        var overview = harbor.overview()
        harbor.bench.setChatState(.known(.ended), of: harbor.berths)
        let made = harbor.bench.newTab(session: "app-late", place: Self.dock)
        harbor.bench.focus(harbor.berth)
        overview.refresh(harbor.bench, ended: harbor.ended)
        #expect(Self.panes(overview).suffix(2) == [harbor.tide, harbor.berths])
        #expect(Self.panes(overview).contains(made))
        #expect(overview.chosen == harbor.berth)
    }
}

/// The property: for any cards and any keys, filters and changes, the chosen card is one shown
/// (none only when none is) and the order always holds invariant 2, last use read from a model of
/// which pane was in front after each step, not from the workbench's own dates.
@Suite(.timeLimit(.minutes(1))) struct SessionsOverviewPropertyTests {
    static let places = [SessionsOverviewTests.dock, SessionsOverviewTests.pier, Place.thisMac(folder: "/")]
    static let states: [Open<ChatState>] = [.known(.needsYou), .known(.yourTurn), .known(.error), .known(.working), .known(.idle), .known(.ended), .unknown("x")]
    static let queries = ["", "d", "dock", "PIER", "this", "chat", "zz", "é"]
    static let keys: [SessionsOverview.Key] = [.left, .right, .up, .down, .open, .back, .end]

    /// Which rank invariant 2 gives a pane, from its state alone, as an oracle.
    static func rank(_ pane: Pane, ended: Bool) -> Int {
        if ended { return 5 }
        guard pane.form == .chat, case let .known(state)? = pane.chatState else { return 4 }
        return [ChatState.needsYou: 0, .yourTurn: 1, .error: 2, .working: 3, .idle: 4, .ended: 5][state] ?? 4
    }

    static func breaches(_ overview: SessionsOverview, _ bench: Workbench, ended: [PaneID: Date], used: [PaneID: Int]) -> [String] {
        var said: [String] = []
        let shown = overview.shown.map(\.pane)
        if let chosen = overview.chosen, !shown.contains(chosen) { said.append("chosen \(chosen) is not shown") }
        if overview.chosen == nil, !shown.isEmpty { said.append("nothing chosen among \(shown.count)") }
        let strip = bench.tabs.flatMap(\.layout.leaves)
        if Set(overview.all.map(\.pane)) != Set(strip) || overview.all.count != strip.count { said.append("not a card per pane") }
        let all = overview.all.map(\.pane)
        for (one, other) in zip(all, all.dropFirst()) {
            guard let first = bench.panes[one], let second = bench.panes[other] else { continue }
            let ranks = (rank(first, ended: ended[one] != nil || first.chatState == .known(.ended)), rank(second, ended: ended[other] != nil || second.chatState == .known(.ended)))
            let strips = (strip.firstIndex(of: one) ?? 0, strip.firstIndex(of: other) ?? 0)
            if ranks.0 > ranks.1 { said.append("\(one) of rank \(ranks.0) before \(other) of rank \(ranks.1)") }
            guard ranks.0 == ranks.1 else { continue }
            if ranks.0 == 4, used[one, default: 0] != used[other, default: 0] {
                if used[one, default: 0] < used[other, default: 0] { said.append("\(one) used before \(other) and shown first") }
            } else if ranks.0 == 5, (ended[one] ?? .distantPast) != (ended[other] ?? .distantPast) {
                if (ended[one] ?? .distantPast) < (ended[other] ?? .distantPast) { said.append("\(one) ended before \(other) and shown first") }
            } else if strips.0 > strips.1 {
                said.append("\(one) and \(other) out of the strip's order")
            }
        }
        return said
    }

    @Test func theChosenCardIsAlwaysShownAndTheOrderAlwaysHolds() {
        var random = WholenessTests.Seeded(state: 0x5E55_1045)
        var steps = 0
        for _ in 0 ..< 300 {
            var bench = Workbench()
            var ended: [PaneID: Date] = [:]
            var made = 0
            var used: [PaneID: Int] = [:]
            func note() {
                if let front = bench.focusedPane?.id { used[front] = steps }
            }
            func open() {
                made += 1
                let place = Self.places.randomElement(using: &random)!
                if place.onRunner, Bool.random(using: &random) {
                    let pane = bench.newChat(in: place, agent: SessionsOverviewTests.claude)
                    if Bool.random(using: &random) { bench.bind(pane, to: "chat-\(made)") }
                } else {
                    bench.newTab(session: "s-\(made)", place: place)
                }
            }
            for _ in 0 ..< Int.random(in: 0 ... 9, using: &random) {
                steps += 1
                open()
                note()
            }
            var overview = SessionsOverview(bench, ended: ended, fitting: Int.random(in: 1 ... 5, using: &random))
            for _ in 0 ..< 60 {
                steps += 1
                let ids = bench.panes.keys.sorted()
                switch Int.random(in: 0 ..< 11, using: &random) {
                case 0 ... 3: overview.press(Self.keys.randomElement(using: &random)!)
                case 4: overview.filter(Self.queries.randomElement(using: &random)!)
                case 5: if let id = ids.randomElement(using: &random) { bench.setChatState(Self.states.randomElement(using: &random)!, of: id) }
                case 6: if let id = ids.randomElement(using: &random) { bench.focus(id) }
                case 7: if let id = ids.randomElement(using: &random) { ended[id] = Date(timeIntervalSince1970: Double(Int.random(in: 0 ... 3, using: &random))) }
                case 8: if let id = ids.randomElement(using: &random) { bench.close(id); ended[id] = nil }
                case 9: _ = bench.split(.sideBySide, session: "split-\(steps)", place: Self.places[0], in: SessionsOverviewTests.room, minimum: SessionsOverviewTests.least, scale: 2)
                default: open()
                }
                note()
                overview.refresh(bench, ended: ended)
                overview.fit(Int.random(in: 1 ... 5, using: &random))
                let said = Self.breaches(overview, bench, ended: ended, used: used)
                #expect(said.isEmpty, "step \(steps): \(said)")
                if !said.isEmpty { return }
            }
        }
        #expect(steps > 18000)
    }
}
