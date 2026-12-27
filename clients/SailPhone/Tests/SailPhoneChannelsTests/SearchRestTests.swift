import Foundation
import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailSession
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
        #expect(SearchTiles.kinds.map(SearchWords.prompt) == ["Search threads", "Search messages", "Search people", "Search artifacts", "Search knowledge"])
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

    /// While a chip stands in the field, the field holds an unseen mark before the words, so a backspace with no words left takes the
    /// mark and so the chip; the words are read without it.
    @Test func aChipsFieldHoldsTheWordsBehindAnUnseenMark() {
        #expect(SearchChipText.shown("", chip: true) == "\u{200B}")
        #expect(SearchChipText.shown("glo", chip: true) == "\u{200B}glo")
        #expect(SearchChipText.shown("glo", chip: false) == "glo")
        #expect(SearchChipText.read("\u{200B}glob", chip: true) == SearchChipText.Read(text: "glob", letsGo: false))
        #expect(SearchChipText.read("glob", chip: false) == SearchChipText.Read(text: "glob", letsGo: false))
    }

    @Test func aBackspaceOnAnEmptyFieldLetsTheChipGo() {
        #expect(SearchChipText.read("", chip: true) == SearchChipText.Read(text: "", letsGo: true))
        #expect(SearchChipText.read("", chip: false) == SearchChipText.Read(text: "", letsGo: false))
    }

    /// The mark moved or typed around keeps the chip (only its going lets the chip go), and never reaches the words asked.
    @Test func theMarkNeverReachesTheWordsAndOnlyItsGoingLetsTheChipGo() {
        #expect(SearchChipText.read("g\u{200B}lo", chip: true) == SearchChipText.Read(text: "glo", letsGo: false))
        #expect(SearchChipText.read("glo", chip: true) == SearchChipText.Read(text: "glo", letsGo: true))
        #expect(SearchChipText.read("\u{200B}\u{200B}a", chip: true) == SearchChipText.Read(text: "a", letsGo: false))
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
        #expect(read.allSatisfy { $0.title.marks.isEmpty && $0.snippet == nil && $0.age.isEmpty && $0.mark == .idle })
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
