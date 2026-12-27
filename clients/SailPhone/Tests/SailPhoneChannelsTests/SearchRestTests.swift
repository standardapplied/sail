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
        #expect(SearchShows(text: "", focused: false, searches: false, asks: false, tiles: true) == .tiles)
        #expect(SearchShows(text: "", focused: false, searches: true, asks: false, tiles: true) == .tiles)
        #expect(SearchShows(text: "", focused: true, searches: false, asks: false, tiles: true) == .tiles)
    }

    @Test func focusedWithSearchesMadeTheyShowInPlaceOfTheTiles() {
        #expect(SearchShows(text: "", focused: true, searches: true, asks: false, tiles: true) == .before)
    }

    @Test func aFirstCharacterLeavesTheTilesOrTheSearchesMadeAsTheyWere() {
        #expect(SearchShows(text: "n", focused: true, searches: false, asks: false, tiles: true) == .tiles)
        #expect(SearchShows(text: "n", focused: true, searches: true, asks: false, tiles: true) == .before)
    }

    @Test func wordsAskedGiveWayToWhatIsFound() {
        #expect(SearchShows(text: "no", focused: true, searches: true, asks: true, tiles: true) == .asked)
        #expect(SearchShows(text: "no", focused: false, searches: false, asks: true, tiles: true) == .asked)
    }

    @Test func aChannelsSearchHasNoTiles() {
        #expect(SearchShows(text: "", focused: false, searches: false, asks: false, tiles: false) == .before)
        #expect(SearchShows(text: "no", focused: true, searches: false, asks: true, tiles: false) == .asked)
    }
}
