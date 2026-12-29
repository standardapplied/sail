import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailSession
import SailTouchLook
import SwiftUI

/// Delete sandbox, asked first (V8 rule 16): a sheet as tall as what it holds, its question, what a delete does, then what Sail finds
/// it would lose, read as the sheet opens (skeleton lines in the list's place while it looks): each repository and the work it holds,
/// in the Mac's words, or that it found nothing; why it could not look, with Look again. Cancel, quiet, and Delete sandbox, the one
/// destructive button, on once Sail looked; pressed, it sends that look's word and turns busy in place, and the sheet goes once the
/// stream says the sandbox is gone. A refusal is said in the server's words, with Look again. Asked while the sandbox runs (the
/// server refuses a running sandbox a delete), it says to stop it first and offers that one act, Stop sandbox, busy in place; once
/// it is stopped the same sheet looks and asks the delete.
struct DeleteSandboxSheet: View {
    private static let kinds: SessionStore.Changed = [.thread, .threads, .computers, .connection]

    let session: PhoneSession
    let thread: String
    /// Told once the delete is sent.
    let sent: () -> Void
    /// The last look's answer, kept while the delete it confirmed is on its way (the store lets the look go once it is sent).
    @State private var looked: ComputerHoldings?
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let _ = session.watch(Self.kinds)
        let store = session.store
        let current = store.computerLook?.thread == thread ? store.computerLook : nil
        let holdings = current?.holdings ?? looked
        let outcome = store.computerEnds[thread].flatMap { end -> CommandOutcome? in
            if case .delete = end.verb { store.outcome(ofComputerEnd: thread) } else { nil }
        }
        let model = DeleteSandboxModel(holdings: holdings, failed: current?.failed, deleting: outcome == .underWay)
        let state = store.held(thread: thread)?.computer.state
        if state == .known(.running) || state == .known(.starting) {
            stopFirst(store)
        } else {
            asks(model, store: store, holdings: holdings, outcome: outcome)
        }
    }

    /// The sheet while the sandbox runs: stop it first, with Stop sandbox, busy in place while the stop is on its way.
    private func stopFirst(_ store: SessionStore) -> some View {
        let stopping = store.computerEnds[thread]?.verb == .stop && store.outcome(ofComputerEnd: thread) == .underWay
        return VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(SandboxWords.deleteTitle)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            Text(DeleteWords.stopFirst)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Look.Space.s) {
                Button(SandboxPageWords.cancel) { dismiss() }
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look))
                    .accessibilityIdentifier("delete-sandbox-cancel")
                Button { store.stopComputer(thread: thread) } label: {
                    BusyLabel(DeleteWords.stop, busy: stopping, saying: SandboxPageWords.stopping).frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(stopping)
                .accessibilityIdentifier("delete-sandbox-stop")
            }
            .padding(.top, Look.Space.xs)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .sailSheet(.fitted(first: DeleteMeasure.stopFirst))
        .onChange(of: store.held(thread: thread)?.computer.state) { _, now in
            if now == .known(.stopped), store.computerLook?.thread != thread { store.lookAtComputer(thread: thread) }
        }
        .accessibilityIdentifier("delete-sandbox-stop-first")
    }

    /// The sheet once the sandbox is stopped: what a delete does, what it would lose, and Delete sandbox.
    private func asks(_ model: DeleteSandboxModel, store: SessionStore, holdings: ComputerHoldings?, outcome: CommandOutcome?) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(SandboxWords.deleteTitle)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            Text(SandboxWords.deleteBody)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            LossList(stage: model.stage) { lookAgain() }
            if let refusal = Self.refusal(outcome) {
                VStack(alignment: .leading, spacing: Look.Space.xs) {
                    Text(refusal).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                    Button(SandboxWords.lookAgain) { lookAgain() }
                        .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                        .fixedSize()
                }
                .accessibilityIdentifier("delete-sandbox-refusal")
            }
            HStack(spacing: Look.Space.s) {
                Button(SandboxPageWords.cancel) { dismiss() }
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look))
                    .accessibilityIdentifier("delete-sandbox-cancel")
                Button {
                    guard let confirm = model.confirm else { return }
                    looked = holdings
                    store.deleteComputer(thread: thread, confirm: confirm)
                    sent()
                } label: {
                    BusyLabel(SandboxWords.delete, busy: model.deleting, saying: SandboxPageWords.deleting).frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(kind: .destructivePrimary, look: look))
                .disabled(!model.deletes || Self.refusal(outcome) != nil)
                .accessibilityIdentifier("delete-sandbox-confirm")
            }
            .padding(.top, Look.Space.xs)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .easesSteps(on: model)
        .sailSheet(.fitted(first: DeleteMeasure.first))
        .haptic(.refused, trigger: Self.refusal(outcome)) { _, words in words != nil }
        .interactiveDismissDisabled(model.deleting)
        .onAppear {
            if store.computerLook?.thread != thread, store.held(thread: thread)?.computer.state == .known(.stopped) { store.lookAtComputer(thread: thread) }
        }
        .onDisappear {
            store.endLook()
            if Self.refusal(outcome) != nil { store.discard(computerEnd: thread) }
        }
        .onChange(of: store.held(thread: thread)?.computer.state) { _, state in
            if state == .known(.none) { dismiss() }
        }
        .accessibilityIdentifier("delete-sandbox-sheet")
    }

    /// A delete the server refused, or whose answer never came, in words.
    private static func refusal(_ outcome: CommandOutcome?) -> String? {
        switch outcome {
        case let .refused(words)?: words
        case .unconfirmed?: SandboxWords.notKnownDeleted
        case .underWay?, .made?, nil: nil
        }
    }

    /// Looks again at what it holds, the refused delete let go: its word is stale, and a delete sends the new look's.
    private func lookAgain() {
        let store = session.store
        store.discard(computerEnd: thread)
        looked = nil
        store.lookAtComputer(thread: thread)
    }
}

/// What deleting it loses, line by line as ``SandboxLoss`` says it: a repository's path strong, each kind counted, its first names in
/// the code face, the rest counted small, what Sail cannot see small and apart. Skeleton lines while Sail looks; why it could not,
/// with Look again. It scrolls where it runs long, the sheet no taller than ``DeleteMeasure/list`` for it.
private struct LossList: View {
    let stage: DeleteSandboxModel.Stage
    let again: () -> Void
    /// The skeleton of the look showed, so what it found fades in.
    @State private var arrived = false
    @Environment(\.look) private var look

    var body: some View {
        switch stage {
        case .looking:
            TouchLoader([.subHead, .list(level: 0, glyph: false), .list(level: 0, glyph: false)], waitsOn: "Waiting for the server", said: SandboxWords.looking) {
                arrived = true
            }
            .accessibilityIdentifier("delete-sandbox-looking")
        case let .failed(words):
            VStack(alignment: .leading, spacing: Look.Space.s) {
                Text(words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                Button(SandboxWords.lookAgain, action: again)
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                    .fixedSize()
            }
            .transition(TouchLoader.arrival(arrived))
        case let .looked(lines):
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        LossLine(line: line, first: index == 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: DeleteMeasure.list)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(SandboxWords.loses)
            .accessibilityValue(lines.map(\.said).joined(separator: ", "))
            .accessibilityIdentifier("delete-sandbox-loses")
            .transition(TouchLoader.arrival(arrived))
        }
    }
}

private struct LossLine: View {
    let line: SandboxLoss.Line
    let first: Bool
    @Environment(\.look) private var look

    var body: some View {
        Group {
            switch line {
            case .shared, .nothing, .loses: Text(line.said).sailText(.body).foregroundStyle(Color(look.text))
            case .unread: Text(line.said).sailText(.body).foregroundStyle(Color(look.error))
            case .repository: Text(line.said).sailText(.labelStrong).foregroundStyle(Color(look.text))
            case .missing: Text(line.said).sailText(.body).foregroundStyle(Color(look.textSecondary))
            case .kind: Text(line.said).sailText(.body).foregroundStyle(Color(look.text))
            case .named: Text(line.said).sailMono(.code).foregroundStyle(Color(look.textSecondary)).lineLimit(1).truncationMode(.middle)
            case .more: Text(line.said).sailText(.small).foregroundStyle(Color(look.textSecondary))
            case .notSeen: Text(line.said).sailText(.small).foregroundStyle(Color(look.textTertiary))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, first ? 0 : Self.above(line))
    }

    /// A new part begins a paragraph apart: a repository, one missing, what Sail cannot see.
    private static func above(_ line: SandboxLoss.Line) -> Double {
        switch line {
        case .repository, .missing, .notSeen, .unread: Look.Space.m
        case .kind: Look.Space.xs
        default: 0
        }
    }
}

/// What the delete's sheet says while the sandbox runs.
enum DeleteWords {
    static let stopFirst = "Stop this sandbox before deleting it.", stop = "Stop sandbox"
}

enum DeleteMeasure {
    /// The sheet's height while it asks to stop the sandbox first: its question, one line, its buttons.
    static let stopFirst = 200.0
    /// The sheet's height before it is measured: its question, a body of two lines, a look of three and its buttons.
    static let first = 340.0
    /// The most the list stands before it scrolls.
    static let list = 260.0
}
