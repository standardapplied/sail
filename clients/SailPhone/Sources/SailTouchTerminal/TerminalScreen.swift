import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
import SailTouchLook
import SwiftUI

/// A terminal session's screen: its cells from edge to edge inside the safe area, drawn as the Mac draws them, the history under a
/// finger. The view fills the screen under the keyboard and fits its grid above it itself, so the keyboard resizes no layer. The title and the keyboard's button are in the navigation bar of the stack that shows it.
///
/// What it says of the connection is the Mac's, in the same words at the same moments (``TerminalLife``): a first attach is the
/// terminal's ground and then its loader (``AttachCover``), which lifts when the screen first shows, never while its replay paints or
/// before it has its size (``FirstShowGate``, the Mac's decision); a lost connection keeps the last screen under a wash and says so in a
/// quiet line under the title once 150 ms passed; a connection that gave up says why in a capsule under the bar that asks again
/// (``LifePill``); a session that is over or could not be reached says why in the card, with what helps (``LifeCard``). While the session cannot be typed into it takes no keys. The owner gives the link once it has one (a Cloud terminal is
/// opened through a runner's door); until then the screen is connecting.
public struct TerminalScreen: View {
    private let title: String
    private let place: String
    private let link: (any TerminalLink)?
    private let phase: TerminalLife
    private let retry: (@MainActor () -> Void)?
    private let fonts: Result<TerminalFonts, any Error>
    private let onEvent: @MainActor (SessionEvent) -> Void
    private let given: FirstShowGate?
    private let keyboardUp: Bool

    /// `place` is the computer's name as the loader and the card say it. `link` is what is drawn and typed into, nil until the owner
    /// has it; `phase` is where the owner's own steps stand (opening the session, a failed sign-in), live once the link tells its
    /// own. `retry` is asked for by the card's button. `firstShow` is the session's own gate where its owner keeps one and tells it
    /// every event, so a screen that comes back to a session already shown covers nothing; without one the screen keeps its own,
    /// told what its view hears. `keyboardUp` opens it with the phone's keyboard raised.
    public init(
        title: String, place: String, link: (any TerminalLink)?, phase: TerminalLife = .live, retry: (@MainActor () -> Void)? = nil,
        fonts: Result<TerminalFonts, any Error> = TerminalFontsLocator.shared, firstShow: FirstShowGate? = nil,
        onEvent: @escaping @MainActor (SessionEvent) -> Void = { _ in }, keyboardUp: Bool = false
    ) {
        self.title = title
        self.place = place
        self.link = link
        self.phase = phase
        self.retry = retry
        self.fonts = fonts
        self.onEvent = onEvent
        given = firstShow
        self.keyboardUp = keyboardUp
    }

    @State private var handle = TerminalHandle()
    @State private var own = FirstShowGate()
    @State private var told: TerminalLife?
    @State private var asked: PasteAsk?
    /// A lost connection still lost once it has been quiet for its 150 ms: the wash and the card show, the screen takes no keys.
    @State private var lostSaid = false
    @AppStorage("sail.terminal.fontPoints") private var points = TerminalView.startingPoints
    @Environment(\.look) private var look

    /// The quiet line under the title while the connection is made again: nothing covers the screen and nothing is pressed, since
    /// the app is already trying.
    static let reconnecting = "Reconnecting…"

    /// What is said: the owner's phase while it is not live, the session's own after.
    var shown: TerminalLife {
        guard link != nil else { return phase == .live ? .connecting : phase }
        return phase == .live ? told ?? .live : phase
    }

    /// The gate that decides when the screen shows: the owner's, kept with the session, else this screen's.
    private var gate: FirstShowGate {
        given ?? own
    }

    /// Whether the loader's lines are put away while the card says the connection failed or is tried again: the ground alone stays.
    var hushed: Bool {
        !gate.shown && shown != .connecting && shown != .live
    }

    /// The card now over the screen: a lost connection's only once it was quiet for long enough; the screen not drawn at all says so.
    var card: TerminalLife.Card? {
        if let failure = handle.failure { return TerminalLife.Card(said: failure, tone: .warning, typing: false, offer: nil) }
        return shown.washes && !lostSaid ? nil : shown.card(in: place)
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color(look.terminal).ignoresSafeArea()
            if let link, handle.failure == nil {
                TerminalRepresentable(
                    link: link, fonts: fonts, handle: handle, gate: gate, points: points, takesKeys: shown.takesKeys && !lostSaid,
                    onEvent: { event in
                        if case let .phase(session) = event { told = TerminalLife(session) }
                        if given == nil { gate.heard(event) }
                        onEvent(event)
                    },

                    confirmPaste: { question, answer in asked = PasteAsk(question: question, answer: answer) },
                    onFontSize: { points = $0 }
                )
                .ignoresSafeArea(.keyboard)
                .id(ObjectIdentifier(link))
                .accessibilityLabel("Terminal")
                Color(look.terminal).opacity(Look.reconnectDim).opacity(lostSaid ? 1 : 0).allowsHitTesting(false)
            }
            if handle.failure == nil {
                AttachCover(place: place, fonts: fonts, points: points, ready: gate.shown, hushed: hushed)
            }
            if let card, !card.typing {
                if card.offer == .reconnectNow {
                    LifePill(card: card, act: retry).transition(.opacity)
                } else {
                    LifeCard(card: card, act: retry)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, Look.Space.x3l)
                        .transition(.opacity)
                }
            }
        }
        .animation(.linear(duration: Look.Timing.fade), value: lostSaid)
        .animation(.linear(duration: Look.Timing.fade), value: card)
        .task(id: shown.washes) {
            lostSaid = false
            guard shown.washes else { return }
            try? await Task.sleep(for: .seconds(shown.quiet))
            if !Task.isCancelled { lostSaid = true }
        }
        .barTitle(title, detail: card?.typing == true ? Self.reconnecting : nil)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { handle.toggleKeyboard() } label: {
                    (handle.holdsKeys ? BarSymbol.hideKeyboard : .keyboard).image
                }
                .disabled(link == nil || !shown.takesKeys)
                .tip(handle.holdsKeys ? "Hide keyboard" : "Show keyboard")
                .accessibilityIdentifier("terminal-keyboard")
            }
        }
        .alert(asked?.question.question ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked?.answer(false); asked = nil } })) {
            Button(PasteQuestion.action) { asked?.answer(true) }
            Button("Cancel", role: .cancel) { asked?.answer(false) }
        } message: {
            Text(PasteQuestion.detail)
        }
        .onChange(of: link == nil) { told = nil }
        .task(id: link.map(ObjectIdentifier.init)) {
            gate.outputs = { [weak link] in link?.outputs ?? 0 }
            guard keyboardUp, link != nil else { return }
            try? await Task.sleep(for: .milliseconds(600))
            handle.showKeyboard()
        }
    }
}

/// A paste waiting on the person's word, answered once.
@MainActor
private final class PasteAsk {
    let question: PasteQuestion
    private var reply: (@MainActor (Bool) -> Void)?

    init(question: PasteQuestion, answer: @escaping @MainActor (Bool) -> Void) {
        self.question = question
        reply = answer
    }

    func answer(_ yes: Bool) {
        let give = reply
        reply = nil
        give?(yes)
    }
}
