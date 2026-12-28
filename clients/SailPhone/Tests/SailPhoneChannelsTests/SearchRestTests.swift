import Foundation
import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailSession
import SailPhoneSession
import SailPhoneSessionDemo
import Testing
@testable import SailPhoneChannels

/// Search before words: the tiles of the kinds a search narrows to (owner, 27 Dec: a tile is a filter, it never leaves Search), the
/// field's chip that carries the filter chosen, what the page shows as the field is focused, filtered and typed in, and what a filter
/// shows before words from what the app already holds.
@MainActor
struct SearchRestTests {
    @Test func theTilesAreTheFiveKindsASearchNarrowsToInTheirOrder() {
        #expect(SearchTiles.kinds == [.threads, .messages, .people, .artifacts, .knowledge])
        #expect(SearchTiles.kinds.map(SearchWords.name) == ["Threads", "Messages", "People", "Artifacts", "Knowledge"])
    }

    @Test func eachTilesGlyphIsItsOwnFromTheAppsSet() {
        let glyphs = SearchTiles.kinds.map(SearchTiles.symbol)
        #expect(glyphs == [.bubble, .messages, .people, .document, .knowledge])
        #expect(Set(glyphs).count == glyphs.count)
    }

    @Test func atRestAndFocusedWithNoSearchesMadeTheTilesShow() {
        #expect(SearchShows(focused: false, searches: false, asks: false, tiles: true, filtered: false) == .tiles)
        #expect(SearchShows(focused: false, searches: true, asks: false, tiles: true, filtered: false) == .tiles)
        #expect(SearchShows(focused: true, searches: false, asks: false, tiles: true, filtered: false) == .tiles)
    }

    @Test func focusedWithSearchesMadeTheyShowInPlaceOfTheTiles() {
        #expect(SearchShows(focused: true, searches: true, asks: false, tiles: true, filtered: false) == .before)
    }

    /// A tile chosen narrows the search: before words, the newest of its kind take the tiles' place, focused or not, searches made
    /// before or none.
    @Test func aFilterChosenBeforeWordsShowsTheNewestOfItsKind() {
        #expect(SearchShows(focused: true, searches: false, asks: false, tiles: true, filtered: true) == .latest)
        #expect(SearchShows(focused: true, searches: true, asks: false, tiles: true, filtered: true) == .latest)
        #expect(SearchShows(focused: false, searches: false, asks: false, tiles: true, filtered: true) == .latest)
    }

    @Test func wordsAskedGiveWayToWhatIsFoundFocusedOrNotFilteredOrNot() {
        #expect(SearchShows(focused: true, searches: true, asks: true, tiles: true, filtered: false) == .asked)
        #expect(SearchShows(focused: false, searches: false, asks: true, tiles: true, filtered: false) == .asked)
        #expect(SearchShows(focused: true, searches: false, asks: true, tiles: true, filtered: true) == .asked)
    }

    @Test func aChannelsSearchHasNoTiles() {
        #expect(SearchShows(focused: false, searches: false, asks: false, tiles: false, filtered: false) == .before)
        #expect(SearchShows(focused: true, searches: false, asks: true, tiles: false, filtered: false) == .asked)
    }

    @Test func theTilesStandInTwoColumnsAndInOneAtTheAccessibilitySizes() {
        #expect(SearchTileMeasure.columns(false) == 2)
        #expect(SearchTileMeasure.columns(true) == 1)
    }

    @Test func theFieldsPlaceholderNamesTheKindItIsNarrowedTo() {
        #expect(SearchWords.prompt(.all) == "Search")
        #expect(SearchTiles.kinds.map { SearchWords.prompt($0) } == ["Search threads", "Search messages", "Search people", "Search artifacts", "Search knowledge"])
        let large = SearchTiles.kinds.map { SearchWords.prompt($0, accessibilitySize: true) }
        #expect(large == ["Search", "Search", "Search", "Search", "Search"], "at the accessibility sizes the chip beside it names the kind")
        #expect(SearchWords.prompt(.all, accessibilitySize: true) == "Search")
    }

    /// What the field holds is what is asked: fewer than two characters (spaces alone among them) ask nothing, so the page stays
    /// as it was.
    @Test func fewerThanTwoCharactersAskNothing() {
        #expect(!SearchScreen.asks("", shown: false))
        #expect(!SearchScreen.asks("n", shown: false))
        #expect(!SearchScreen.asks(" n  ", shown: false))
        #expect(SearchScreen.asks("no", shown: false))
        #expect(!SearchScreen.asks(String(repeating: "a", count: 201), shown: false), "too long, with nothing found to keep showing")
        #expect(SearchScreen.asks(String(repeating: "a", count: 201), shown: true), "too long, what the last words found stays")
    }

    // MARK: The chip

    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A fresh backspace on an empty field lets the chip go; with words in the field it never does.
    @Test func aFreshBackspaceOnAnEmptyFieldLetsTheChipGoAndWordsKeepIt() {
        var backspace = SearchBackspace()
        let withWords = backspace.press(words: "glo", now: Self.start)
        #expect(!withWords)
        var fresh = SearchBackspace()
        let empty = fresh.press(words: "", now: Self.start)
        #expect(empty)
    }

    /// A held backspace that has just emptied the words keeps the chip, however long it is held; a press after letting go takes it.
    @Test func aHeldBackspaceThatEmptiedTheWordsKeepsTheChip() {
        var backspace = SearchBackspace()
        let emptying = backspace.press(words: "g", now: Self.start)
        #expect(!emptying)
        backspace.deleted(leaving: "", now: Self.start)
        var at = Self.start
        var repeats: [Bool] = []
        for _ in 0 ..< 30 {
            at = at.addingTimeInterval(0.1)
            repeats.append(backspace.press(words: "", now: at))
            backspace.deleted(leaving: "", now: at)
        }
        #expect(repeats == Array(repeating: false, count: 30), "a key's repeats")
        let again = backspace.press(words: "", now: at.addingTimeInterval(SearchBackspace.repeatWindow))
        #expect(again)
    }

    /// The field itself: a backspace on it empty lets the chip go once; typing over all its words (select all, then a key) and
    /// deleting words that leave some never do.
    @Test func theFieldLetsTheChipGoOnlyOnAFreshBackspaceWhenEmpty() throws {
        let field = SearchTextField()
        var clock = Self.start
        field.now = { clock }
        var letGo = 0
        field.onEmptyBackspace = { letGo += 1 }
        field.text = "glob"
        let all = try #require(field.textRange(from: field.beginningOfDocument, to: field.endOfDocument))
        field.replace(all, withText: "x")
        #expect(field.text == "x" && letGo == 0, "typing over every word keeps the chip")
        field.text = ""
        clock = clock.addingTimeInterval(1)
        field.deleteBackward()
        #expect(letGo == 1)
        field.onEmptyBackspace = nil
        clock = clock.addingTimeInterval(1)
        field.deleteBackward()
        #expect(letGo == 1, "with no chip there is nothing to let go")
    }

    // MARK: The session

    /// The page is kept for the session it was made from: another session (a sign-out, another company) makes it anew.
    @Test func thePageIsMadeAnewForAnotherSession() {
        let one = PhoneSession(store: SessionStore(client: SailClient(transport: DemoServer(goldens: Support.goldens), token: "one")))
        let other = PhoneSession(store: SessionStore(client: SailClient(transport: DemoServer(goldens: Support.goldens), token: "other")))
        #expect(SearchScreen.identity(of: one) == SearchScreen.identity(of: one))
        #expect(SearchScreen.identity(of: one) != SearchScreen.identity(of: other))
    }

    // MARK: The newest of a kind, before words

    @Test func threadsBeforeWordsAreThePersonsRecentThreadsInTheirOrder() {
        let recents = [
            Recent(kind: .thread, place: "t2", title: "Ship the header", subtitle: "# app"),
            Recent(kind: .terminal, place: "t9/s1", title: "zsh", subtitle: "Computer"),
            Recent(kind: .thread, place: "t1", title: "", subtitle: "deals"),
        ]
        let read = SearchLatest.threads(recents) { _ in nil }
        #expect(read.map(\.id) == ["t2", "t1"])
        #expect(read.map(\.title.text) == ["Ship the header", ArtifactWords.untitled])
        #expect(read.map(\.channel.text) == ["app", "deals"])
        #expect(read.allSatisfy { $0.title.marks.isEmpty && $0.snippet == nil && $0.age.isEmpty && $0.mark == nil && !$0.restricted })
    }

    /// A recent thread the store holds reads as a found one does: its state's mark, and its lock where it is restricted; one in no
    /// state draws no mark.
    @Test func aRecentThreadTheStoreHoldsShowsItsStateAndItsLock() {
        func facts(_ id: String, _ status: Status?) -> ThreadRowFacts {
            ThreadRowFacts(key: .thread(id), row: TwoLineRow(title: id, time: "", detail: "", status: status, keepsGlyphSlot: true))
        }
        let recents = [Recent(kind: .thread, place: "t1", title: "Locked", subtitle: "# app"), Recent(kind: .thread, place: "t2", title: "Quiet", subtitle: "# app")]
        let held: [String: SearchLines.Held] = [
            "t1": SearchLines.Held(facts: facts("t1", Status(.working, said: "Working")), restricted: true),
            "t2": SearchLines.Held(facts: facts("t2", nil), restricted: false),
            "t3": SearchLines.Held(facts: facts("t3", Status(.needsYou, said: "Needs you")), restricted: false),
        ]
        let asked = recents + [Recent(kind: .thread, place: "t3", title: "Asks", subtitle: "# app")]
        let read = SearchLatest.threads(asked) { held[$0] }
        #expect(read.map(\.restricted) == [true, false, false])
        #expect(read.map(\.mark) == [.glyph(.working), nil, nil], "a thread that needs the person draws no mark: its words say it")
        #expect(read.map(\.needsYou) == [false, false, true])
        #expect(read.map(\.state) == ["Working", "", "Needs you"])
    }

    @Test func peopleBeforeWordsAreTheCompanysPeopleTheStoreHoldsOnceEachByName() {
        func member(_ id: String, _ name: String, in channel: String, handle: String? = nil, kind: Member.Kind = .person, left: Bool = false) -> Member {
            Member(channelID: channel, kind: .known(kind), id: id, name: name, handle: handle, left: left)
        }
        let members: [String: [Member]] = [
            "c1": [member("fde_grace", "Grace Hopper", in: "c1", handle: "grace"), member("fde_me", "Uday", in: "c1", handle: "uday"), member("agent", "Codex", in: "c1", kind: .agent)],
            "c2": [member("fde_grace", "Grace Hopper", in: "c2", handle: "grace"), member("fde_ada", "Ada Lovelace", in: "c2"), member("fde_gone", "Alan", in: "c2", left: true)],
        ]
        let read = SearchLatest.people(members, me: "fde_me")
        #expect(read.map(\.id) == ["fde_ada", "fde_grace", "fde_me"])
        #expect(read.map(\.handle.text) == ["", "@grace", "@uday"])
        #expect(read.map(\.you) == [false, false, true])
        #expect(read.allSatisfy { $0.name.marks.isEmpty })
    }

    /// Only Artifacts reads anything before words, the company's list's first page, held while its filter shows; the rest show what
    /// the app holds, or nothing.
    @Test func onlyTheArtifactsFilterHoldsAListBeforeWords() {
        #expect(SearchLatest.list(.artifacts) == SessionStore.everyArtifact)
        #expect([SearchModel.Scope.all, .threads, .messages, .people, .knowledge].map(SearchLatest.list) == [nil, nil, nil, nil, nil])
    }
}
