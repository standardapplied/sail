import SailRenderer
import SailSurface
import SailTerminal
@testable import SailTouchTerminal
import Testing

@MainActor
struct ScreenTests {
    private func screen(link: (any TerminalLink)?, phase: TerminalLife = .live) -> TerminalScreen {
        TerminalScreen(title: "dock", place: "harbor", link: link, phase: phase, fonts: .failure(Missing()))
    }

    private struct Missing: Error {}

    @Test func noLinkYetIsConnectingWhateverTheOwnerSays() {
        #expect(screen(link: nil).shown == .connecting)
        #expect(screen(link: nil, phase: .failed("No route.")).shown == .failed("No route."))
        #expect(screen(link: nil, phase: .failed("No route.")).card == TerminalLife.failed("No route.").card(in: "harbor"))
    }

    @Test func aLinkIsLiveUntilTheOwnerOrTheSessionSaysOtherwise() throws {
        let link = try RecordingLink()
        #expect(screen(link: link).shown == .live)
        #expect(screen(link: link, phase: .ended(.ended("Over"))).shown == .ended(.ended("Over")))
    }

    @Test func aFontThatCannotBeReadIsSaidAndMakesNoView() throws {
        let handle = TerminalHandle()
        #expect(handle.terminal(fonts: .failure(Missing()), points: 13) == nil)
        #expect(handle.failure?.hasPrefix("The terminal could not be drawn") == true && handle.view == nil)
    }

    @Test func theHandleMakesOneViewWithTheRowAndTellsWhenItHoldsTheKeys() throws {
        let handle = TerminalHandle()
        let fonts = Result { try TerminalFonts(directory: Fixtures.fonts) }
        let view = try #require(handle.terminal(fonts: fonts, points: 13))
        #expect(handle.terminal(fonts: fonts, points: 13) === view && view.row != nil && !handle.holdsKeys)
        view.onKeys(true)
        #expect(handle.holdsKeys)
    }
}
