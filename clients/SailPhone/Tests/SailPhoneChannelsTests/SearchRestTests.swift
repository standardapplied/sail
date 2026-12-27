import SailDesign
import SailPhoneShell
import Testing
@testable import SailPhoneChannels

/// Search before words: the tiles of the places that lead somewhere today, and what the page shows as the field is focused and typed in.
struct SearchRestTests {
    @Test func theTilesAreThePlacesTheAppHasThatTheTabBarDoesNotReach() {
        #expect(SearchTiles.places == [.knowledge(.top(.company)), .artifacts(thread: nil), .agents, .configure(.skills), .configure(.computers), .configure(.home)])
        #expect(SearchTiles.places.map(\.title) == ["Knowledge", "Artifacts", "Agents", "Skills", "Computers", "Configure"])
    }

    @Test func eachTilesGlyphIsItsOwn() {
        let glyphs = SearchTiles.places.map(\.symbol)
        #expect(Set(glyphs).count == glyphs.count)
    }

    @Test func atRestAndFocusedWithNoSearchesMadeTheTilesShow() {
        #expect(SearchShows(focused: false, searches: false, asks: false, tiles: true) == .tiles)
        #expect(SearchShows(focused: false, searches: true, asks: false, tiles: true) == .tiles)
        #expect(SearchShows(focused: true, searches: false, asks: false, tiles: true) == .tiles)
    }

    @Test func focusedWithSearchesMadeTheyShowInPlaceOfTheTiles() {
        #expect(SearchShows(focused: true, searches: true, asks: false, tiles: true) == .before)
    }

    @Test func wordsAskedGiveWayToWhatIsFoundFocusedOrNot() {
        #expect(SearchShows(focused: true, searches: true, asks: true, tiles: true) == .asked)
        #expect(SearchShows(focused: false, searches: false, asks: true, tiles: true) == .asked)
    }

    @Test func aChannelsSearchHasNoTiles() {
        #expect(SearchShows(focused: false, searches: false, asks: false, tiles: false) == .before)
        #expect(SearchShows(focused: true, searches: false, asks: true, tiles: false) == .asked)
    }

    @Test func theTilesStandInTwoColumnsAndInOneAtTheAccessibilitySizes() {
        #expect(SearchTileMeasure.columns(false) == 2)
        #expect(SearchTileMeasure.columns(true) == 1)
    }

    /// What the field holds is what is asked: fewer than two characters (spaces alone among them) ask nothing, so the page stays
    /// as it was, the scopes not over it.
    @Test func fewerThanTwoCharactersAskNothing() {
        #expect(!SearchScreen.asks("", shown: false))
        #expect(!SearchScreen.asks("n", shown: false))
        #expect(!SearchScreen.asks(" n  ", shown: false))
        #expect(SearchScreen.asks("no", shown: false))
        #expect(!SearchScreen.asks(String(repeating: "a", count: 201), shown: false), "too long, with nothing found to keep showing")
        #expect(SearchScreen.asks(String(repeating: "a", count: 201), shown: true), "too long, what the last words found stays")
    }

    @Test func theScopesStandOnlyOverWhatWasFoundOrOverTheLengthSaid() {
        #expect(SearchScreen.showsScopes(.asked, text: "no"))
        #expect(SearchScreen.showsScopes(.tiles, text: String(repeating: "a", count: 201)))
        #expect(!SearchScreen.showsScopes(.tiles, text: "n"))
        #expect(!SearchScreen.showsScopes(.before, text: "   "))
        #expect(!SearchScreen.showsScopes(.tiles, text: ""))
    }
}
