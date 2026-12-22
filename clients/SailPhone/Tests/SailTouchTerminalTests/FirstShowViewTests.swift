import SailDesign
import SailSurface
import SailTerminal
import SailTerminalWire
@testable import SailTouchTerminal
import Testing
import UIKit

/// When the phone's cover lifts is the shared decision's (``FirstShowGate``), driven here by a real view drawing a real screen and a
/// link that tells what a session tells: the replay as output, the host's words as events. Only the waits are the test's to end.
@MainActor
@Suite(.serialized) struct FirstShowViewTests {
    /// The waits the gate asked for, ended by the test.
    @MainActor private final class Waits {
        private var held: [CheckedContinuation<Void, Never>] = []

        var gate: FirstShowGate {
            FirstShowGate(wait: { _ in await withCheckedContinuation { self.held.append($0) } })
        }

        func elapse() async {
            let over = held
            held = []
            over.forEach { $0.resume() }
            for _ in 0 ..< 20 { await Task.yield() }
        }
    }

    /// A view that draws `bench.link` with `gate` deciding when its screen shows, its events told to the gate as the screen tells them.
    private func decided(by gate: FirstShowGate, _ bench: TerminalBench) {
        gate.outputs = { [link = bench.link] in link.outputs }
        bench.view.decide(gate)
        bench.view.onEvent = { gate.heard($0) }
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
    }

    private func said(_ event: SessionEvent, _ bench: TerminalBench) async {
        bench.link.tell.yield(event)
        await bench.settle()
    }

    /// The replay painting, the size taken and frames drawn between do not show the screen; the program's redraw does, once a frame
    /// is drawn after it.
    @Test func theScreenShowsOnlyWithTheFrameAfterTheProgramsRedraw() async throws {
        let bench = try TerminalBench(), waits = Waits(), gate = waits.gate
        decided(by: gate, bench)
        await said(.phase(.attached), bench)
        await said(.replay(safe: true), bench)
        bench.link.output("history at another size\r\n")
        await bench.tick()
        await said(.resized(TerminalSize(columns: 44, rows: 30)), bench)
        await bench.tick()
        #expect(bench.view.framesDrawn > 0 && !gate.shown, "the replay's frames showed the screen")
        await said(.writerChanged("ada", yours: true), bench)
        await bench.tick()
        #expect(!gate.shown, "the keyboard taken showed the screen before the program redrew")
        bench.link.output("\u{1b}[2Jthe program at its size")
        await bench.tick()
        #expect(!gate.shown, "the frame that drew the redraw showed the screen: it was read before the redraw was known")
        await bench.tick()
        #expect(gate.shown && bench.view.visibleText.contains("the program at its size"))
    }

    /// A program that never redraws shows the screen when its wait is over, and the frame that does is the next one drawn.
    @Test func aProgramThatNeverRedrawsShowsTheScreenWhenItsWaitIsOver() async throws {
        let bench = try TerminalBench(), waits = Waits(), gate = waits.gate
        decided(by: gate, bench)
        await said(.phase(.attached), bench)
        bench.link.output("$ ")
        await said(.writerChanged("ada", yours: true), bench)
        await bench.tick()
        #expect(!gate.shown)
        await waits.elapse()
        await bench.tick()
        #expect(gate.shown)
    }

    /// Another person holds the keyboard: nothing redraws for this client, so the screen shows at the next frame after that word.
    @Test func aKeyboardHeldElsewhereShowsTheScreenAtTheNextFrame() async throws {
        let bench = try TerminalBench(), waits = Waits(), gate = waits.gate
        decided(by: gate, bench)
        await said(.phase(.attached), bench)
        bench.link.output("$ ")
        await bench.tick()
        #expect(!gate.shown)
        await said(.writerChanged("grace", yours: false), bench)
        await bench.tick()
        #expect(gate.shown)
    }

    /// A session that ends while covered shows what it has; a screen that comes back to a session already shown, drawn by another
    /// view, covers nothing and is not covered again by what the session does after.
    @Test func aShownSessionStaysShownForTheNextView() async throws {
        let bench = try TerminalBench(), waits = Waits(), gate = waits.gate
        decided(by: gate, bench)
        await said(.phase(.ended(.closed)), bench)
        await bench.tick()
        #expect(gate.shown)
        bench.view.detach()
        let later = try TerminalBench()
        decided(by: gate, later)
        await said(.phase(.reconnecting(attempt: 1)), later)
        await said(.replay(safe: true), later)
        later.link.output("replayed again")
        await later.tick()
        #expect(gate.shown)
    }

    /// The loader's lines go while the card says the connection failed or is tried again, and only while the screen is covered.
    @Test func theLoadersLinesGoWhileTheCardSpeaksOverTheCover() throws {
        let link = try RecordingLink()
        func screen(_ phase: TerminalLife) -> TerminalScreen {
            TerminalScreen(title: "dock", place: "harbor", link: link, phase: phase, fonts: .failure(Missing()))
        }
        #expect(!screen(.connecting).hushed && !screen(.live).hushed)
        #expect(screen(.reconnecting).hushed && screen(.parked("x")).hushed && screen(.ended(.hostRestarted)).hushed && screen(.failed("x")).hushed)
        let shown = FirstShowGate()
        shown.heard(.phase(.ended(.closed)))
        shown.wantsFrame = {}
        _ = shown.drawn()
        let kept = TerminalScreen(title: "dock", place: "harbor", link: link, phase: .reconnecting, fonts: .failure(Missing()), firstShow: shown)
        #expect(!kept.hushed, "a shown screen under the lost wash has no cover to hush")
    }

    private struct Missing: Error {}
}
