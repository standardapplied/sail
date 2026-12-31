import SailControls
@testable import SailShell
import Testing

/// The places the window showed, Back and Forward among them, and what the jump field lists: pure
/// logic, no window.
@Suite struct PlacesTests {
    static let app = WindowPlace.channel("app", part: .threads, thread: nil)
    static let flaky = WindowPlace.channel("app", part: .threads, thread: "flaky")
    static let board = WindowPlace.channel("app", part: .board, thread: nil)
    static let tide = WindowPlace.terminals("mac-tide")
    static let tab = WindowPlace.terminals(nil)

    static func walked(_ places: [WindowPlace]) -> History {
        var history = History()
        places.forEach { history.visit($0) }
        return history
    }

    static func all(_ place: WindowPlace) -> WindowPlace? {
        place
    }

    /// Goes `step` and requires a place that way.
    static func went(_ history: inout History, _ step: Int, _ restorable: (WindowPlace) -> WindowPlace?) throws -> WindowPlace {
        let going = history.go(step, restorable)
        return try #require(going)
    }

    /// A move the window made by itself takes the place in force, so Back returns to where the person last chose to go; one back
    /// to the place before it takes nothing twice; with nothing in force it is a visit; a person's choice still adds a place.
    @Test func aMoveByItselfReplacesThePlaceInForce() throws {
        var history = Self.walked([Self.app, Self.flaky])
        history.replace(Self.board)
        #expect(history.entries == [Self.app, Self.board] && history.current == Self.board)
        #expect(try Self.went(&history, -1, Self.all) == Self.app)
        history.visit(Self.app)
        var back = Self.walked([Self.app, Self.flaky])
        back.replace(Self.app)
        #expect(back.entries == [Self.app] && back.current == Self.app)
        var fresh = History()
        fresh.replace(Self.tide)
        #expect(fresh.entries == [Self.tide])
        fresh.visit(Self.tab)
        #expect(fresh.entries == [Self.tide, Self.tab])
    }

    @Test func aPlaceInForceVisitedAgainIsNoVisit() {
        let history = Self.walked([Self.app, Self.app, Self.flaky, Self.flaky])
        #expect(history.entries == [Self.app, Self.flaky])
        #expect(history.current == Self.flaky)
    }

    @Test func theBoardKeepsNoThread() {
        #expect(WindowPlace.channel("app", part: .board, open: "flaky") == Self.board)
        #expect(WindowPlace.channel("app", part: .environment, open: "flaky") == .channel("app", part: .environment, thread: nil))
        #expect(WindowPlace.channel("app", part: .threads, open: "flaky") == Self.flaky)
    }

    @Test func backAndForthWalksTheWayAndSettlingThereMovesThePlaceInForce() throws {
        var history = Self.walked([Self.app, Self.flaky, Self.board, .inbox(nil), Self.tide, Self.tab])
        #expect(!history.can(1, Self.all))
        for wanted in [Self.tide, .inbox(nil), Self.board, Self.flaky, Self.app] {
            let going = try Self.went(&history, -1, Self.all)
            #expect(going == wanted)
            history.visit(going)
            #expect(history.current == wanted)
        }
        #expect(!history.can(-1, Self.all), "back past the first place")
        let none = history.go(-1, Self.all)
        #expect(none == nil)
        for wanted in [Self.flaky, Self.board, .inbox(nil), Self.tide, Self.tab] {
            let going = try Self.went(&history, 1, Self.all)
            #expect(going == wanted)
            history.visit(going)
        }
        #expect(history.entries.count == 6, "walking pushed: \(history.entries)")
    }

    @Test func aNewPlaceAfterGoingBackDropsTheWayForward() throws {
        var history = Self.walked([Self.app, Self.flaky, Self.board])
        let back = try Self.went(&history, -1, Self.all)
        history.visit(back)
        history.visit(.inbox(nil))
        #expect(history.entries == [Self.app, Self.flaky, .inbox(nil)])
        #expect(!history.can(1, Self.all))
    }

    @Test func settlingElsewhereThanTheWayIsAVisitAndSettlingNowhereChangesNothing() throws {
        var history = Self.walked([Self.app, Self.flaky, Self.board])
        _ = try Self.went(&history, -1, Self.all)
        history.visit(Self.board)
        #expect(history.current == Self.board && history.entries.count == 3 && history.pending == 1, "a refused restore moved something, or forgot where it was going")
        history.visit(Self.flaky)
        #expect(history.current == Self.flaky && history.entries.count == 3 && history.pending == nil, "the question answered later did not land where Back went")
        _ = try Self.went(&history, -1, Self.all)
        history.visit(.inbox(nil))
        #expect(history.entries == [Self.app, Self.flaky, .inbox(nil)], "a guard's own place is a visit")
    }

    /// Back kept by a guard's question goes nowhere later: the place it was going to, visited after, is pushed as any visit is.
    @Test func aCancelledWayIsNoLongerPending() throws {
        var history = Self.walked([Self.app, Self.flaky])
        _ = try Self.went(&history, -1, Self.all)
        history.cancelPending(1)
        #expect(history.pending == 0, "a going other than the one cancelled was forgotten")
        history.cancelPending(0)
        history.visit(Self.flaky)
        #expect(history.pending == nil && history.current == Self.flaky)
        history.visit(Self.app)
        #expect(history.entries == [Self.app, Self.flaky, Self.app] && history.cursor == 2, "the cancelled way rewound to \(String(describing: history.cursor))")
    }

    @Test func goneOnTheWayAreDroppedAndAThreadGoneIsItsChannel() throws {
        var history = Self.walked([Self.tab, Self.app, Self.tide, Self.flaky, .inbox(nil)])
        let restorable: (WindowPlace) -> WindowPlace? = { place in
            switch place {
            case Self.tide: nil
            case Self.flaky: Self.app
            default: place
            }
        }
        let first = try Self.went(&history, -1, restorable)
        #expect(first == Self.app, "the thread gone is shown as its channel")
        history.visit(first)
        #expect(history.entries == [Self.tab, Self.app, Self.tide, Self.app, .inbox(nil)])
        let second = try Self.went(&history, -1, restorable)
        #expect(second == Self.tab, "the terminal closed, then the channel shown now, were not passed")
        #expect(history.entries == [Self.tab, Self.app, .inbox(nil)])
        history.visit(second)
        #expect(history.current == Self.tab && history.cursor == 0)
        #expect(history.can(1, restorable))
    }

    @Test func nothingShowableThatWayLeavesTheHistoryAsItWas() {
        var history = Self.walked([Self.tide, Self.app])
        let before = history
        let none = history.go(-1) { $0 == Self.tide ? nil : $0 }
        #expect(none == nil)
        #expect(history == before)
    }

    @Test func theOldestGoesPastTheCap() {
        let history = Self.walked((0 ..< History.cap + 5).map { WindowPlace.terminals("mac-\($0)") })
        #expect(history.entries.count == History.cap)
        #expect(history.entries.first == .terminals("mac-5"))
        #expect(history.cursor == History.cap - 1)
    }

    /// A place left and gone is no longer among them: gone back from, it is not ahead; left for another, that takes its place, once.
    @Test func aPlaceLeftAndGoneIsNoLongerThere() {
        var visits = Visits<String>()
        for place in ["list", "row", "form"] { visits.visit(place) }
        #expect(visits.go(-1) { $0 } == "row")
        visits.leave(for: "row")
        #expect(visits.entries == ["list", "row"] && visits.current == "row" && visits.pending == nil)
        visits.visit("form")
        visits.leave(for: "other")
        #expect(visits.entries == ["list", "row", "other"] && visits.current == "other")
        visits.visit("form")
        visits.leave(for: "other")
        #expect(visits.entries == ["list", "row", "other"], "left for the place before it, that is not there twice")
    }

    @Test func recentIsNewestFirstEachOnceWithoutThePlaceInForce() {
        let history = Self.walked([Self.app, Self.tide, Self.app, .inbox(nil), Self.tab])
        #expect(history.recent(8) == [.inbox(nil), Self.app, Self.tide])
        #expect(history.recent(2) == [.inbox(nil), Self.app])
        #expect(history.age(of: Self.app) == 2 && history.age(of: .tasks) == nil)
    }

    @Test func clearingForgetsEverything() {
        var history = Self.walked([Self.app, Self.tide])
        history.clear()
        #expect(history == History())
        #expect(!history.can(-1, Self.all))
    }

    @Test(arguments: [
        ("Fix the flaky upload test", "fix", 0), ("Fix the flaky upload test", "FLAKY", 1), ("Fix the flaky upload test", "lak", 2),
        ("Café menu", "cafe", 0), ("tide-main", "main", 1), ("app", "", nil), ("app", "web", nil), ("app", "  ap ", 0), ("web", "#web", 0), ("web", " # web", 0), ("web", "#", nil),
    ] as [(String, String, Int?)])
    func aTitleMatchesByStartThenWordThenAnywhere(title: String, query: String, wanted: Int?) {
        #expect(Jump.match(title, query) == wanted)
    }

    @Test func rankingGroupsByKindThenMatchThenRecencyThenTitle() {
        let targets = [
            JumpTarget(.terminal, "app server", context: TerminalsWords.terminals, place: Self.tab), JumpTarget(.thread, "Ship the app", context: "# web", place: .channel("web", part: .threads, thread: "ship")),
            JumpTarget(.channel, "web-app", place: .channel("web-app", part: .threads, thread: nil)), JumpTarget(.channel, "app", place: Self.app),
            JumpTarget(.channel, "apple", place: .channel("apple", part: .threads, thread: nil)), JumpTarget(.terminal, "tidal", context: TerminalsWords.terminals, place: Self.tide),
            JumpTarget(.thread, "Apply the fix", context: "# app", place: Self.flaky),
        ]
        let ages: [WindowPlace: Int] = [.channel("apple", part: .threads, thread: nil): 0, Self.app: 4]
        let ranked = Jump.rank(targets, "app") { ages[$0] }
        #expect(ranked.map(\.title) == ["apple", "app", "web-app", "Apply the fix", "Ship the app", "app server"])
    }

    @Test func rankingListsEachPlaceOnceAndAtMostSixAKind() {
        let many = (0 ..< 9).map { JumpTarget(.channel, "app-\($0)", place: .channel("app-\($0)", part: .threads, thread: nil)) }
        let twice = [JumpTarget(.thread, "app", place: Self.flaky), JumpTarget(.thread, "app again", place: Self.flaky)]
        let ranked = Jump.rank(many + twice, "app") { _ in nil }
        #expect(ranked.filter { $0.kind == .channel }.count == Jump.perKind)
        #expect(ranked.filter { $0.place == Self.flaky }.map(\.title) == ["app"])
    }

    /// The window is named for the company and the place shown, outermost first; the welcome, no place, by the app's name.
    @MainActor @Test func theWindowIsNamedForThePlaceShown() {
        #expect(ShellApp.windowTitle(company: "Acme", place: ["# app", "Launch checklist"]) == "Acme · # app · Launch checklist")
        #expect(ShellApp.windowTitle(company: "Acme", place: ["Terminals", "zsh"]) == "Acme · Terminals · zsh")
        #expect(ShellApp.windowTitle(company: "Acme", place: ["Inbox"]) == "Acme · Inbox")
        #expect(ShellApp.windowTitle(company: "Acme", place: []) == ShellApp.title)
    }
}
