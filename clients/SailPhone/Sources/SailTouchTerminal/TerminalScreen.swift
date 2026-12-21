import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
import SailTouchLook
import SwiftUI

/// A terminal session's screen: its cells from edge to edge inside the safe area, drawn as the Mac draws them, the history under a
/// finger. The view fills the screen under the keyboard and fits its grid above it itself, so the keyboard resizes no layer. The title and the keyboard's button are in the navigation bar of the stack that shows it.
///
/// It says one line, over the cells' first rows and covering none of them, so the program is told no size for a line that is about
/// to go: that it is connecting, that the connection dropped and is made again, or why the session ended or could not be
/// reached, with the owner's way to try again. While the session is over it takes no keys. The owner gives the link once it has
/// one (a Cloud terminal is opened through a runner's door); until then the screen is connecting.
public struct TerminalScreen: View {
    private let title: String
    private let link: (any TerminalLink)?
    private let phase: TerminalPhase
    private let retry: (@MainActor () -> Void)?
    private let fonts: Result<TerminalFonts, any Error>
    private let onEvent: @MainActor (SessionEvent) -> Void
    private let keyboardUp: Bool

    /// `link` is what is drawn and typed into, nil until the owner has it; `phase` is where the owner's own steps stand (opening the
    /// session, a failed sign-in), live once the link tells its own. `retry` is asked for by the line's button. `keyboardUp` opens
    /// it with the phone's keyboard raised.
    public init(
        title: String, link: (any TerminalLink)?, phase: TerminalPhase = .live, retry: (@MainActor () -> Void)? = nil,
        fonts: Result<TerminalFonts, any Error> = TerminalFontsLocator.shared, onEvent: @escaping @MainActor (SessionEvent) -> Void = { _ in },
        keyboardUp: Bool = false
    ) {
        self.title = title
        self.link = link
        self.phase = phase
        self.retry = retry
        self.fonts = fonts
        self.onEvent = onEvent
        self.keyboardUp = keyboardUp
    }

    @State private var handle = TerminalHandle()
    @State private var told: TerminalPhase?
    @State private var asked: PasteAsk?
    @AppStorage("sail.terminal.fontPoints") private var points = TerminalView.startingPoints
    @Environment(\.look) private var look

    /// What the line says: the owner's phase while it is not live, the session's own after.
    var shown: TerminalPhase {
        guard link != nil else { return phase == .live ? .connecting : phase }
        return phase == .live ? told ?? .live : phase
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color(look.terminal).ignoresSafeArea()
            if let link, handle.failure == nil {
                TerminalRepresentable(
                    link: link, fonts: fonts, handle: handle, points: points, takesKeys: shown.takesKeys,
                    onEvent: { event in
                        if case let .phase(session) = event { told = TerminalPhase(session) }
                        onEvent(event)
                    },
                    confirmPaste: { question, answer in asked = PasteAsk(question: question, answer: answer) },
                    onFontSize: { points = $0 }
                )
                .ignoresSafeArea(.keyboard)
                .id(ObjectIdentifier(link))
                .accessibilityLabel("Terminal")
                if shown == .reconnecting { Color(look.terminal).opacity(Look.reconnectDim).allowsHitTesting(false) }
            }
            if let failure = handle.failure {
                Line(text: failure, wrong: true, action: nil)
            } else if let line = shown.line {
                Line(text: line, wrong: shown.isWrong, working: !shown.isWrong, action: shown.canRetry ? retry.map { ("Try again", $0) } : nil)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { handle.toggleKeyboard() } label: {
                    Image(systemName: handle.holdsKeys ? "keyboard.chevron.compact.down" : "keyboard")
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

/// The one line over the cells: quiet while something is under way, with a mark of the danger red where something is wrong, and
/// one thing to press.
private struct Line: View {
    let text: String
    let wrong: Bool
    var working = false
    let action: (title: String, run: @MainActor () -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            if working {
                ProgressView().controlSize(.small).tint(Color(look.textSecondary))
            } else if wrong {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Color(look.error)).accessibilityHidden(true)
            }
            Text(text)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action.title) { action.run() }
                    .sailText(.labelStrong)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("terminal-retry")
            }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.vertical, Look.Space.m)
        .background(Color(look.surfacePop), in: RoundedRectangle(cornerRadius: Look.Corner.panel))
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.panel).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
        .padding(Look.Space.l)
        .frame(maxWidth: Look.readableWidth)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("terminal-line")
    }
}
