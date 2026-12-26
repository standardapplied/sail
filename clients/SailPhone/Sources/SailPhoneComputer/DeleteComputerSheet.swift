import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailSession
import SailTouchLook
import SwiftUI

/// Delete computer, asked first (V8 rule 16): a sheet as tall as what it holds, its question, what a delete does, then what Sail finds
/// it would lose, read as the sheet opens (skeleton lines in the list's place while it looks): each repository and the work it holds,
/// in the Mac's words, or that it found nothing; why it could not look, with Look again. Cancel, quiet, and Delete computer, the one
/// destructive button, on once Sail looked; pressed, it sends that look's word and turns busy in place, and the sheet goes once the
/// stream says the computer is gone. A refusal is said in the server's words, with Look again.
struct DeleteComputerSheet: View {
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
        let model = DeleteComputerModel(holdings: holdings, failed: current?.failed, deleting: outcome == .underWay)
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(ComputerWords.deleteTitle)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            Text(ComputerWords.deleteBody)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            LossList(stage: model.stage) { lookAgain() }
            if let refusal = Self.refusal(outcome) {
                VStack(alignment: .leading, spacing: Look.Space.xs) {
                    Text(refusal).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                    Button(ComputerWords.lookAgain) { lookAgain() }
                        .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                        .fixedSize()
                }
                .accessibilityIdentifier("delete-computer-refusal")
            }
            HStack(spacing: Look.Space.s) {
                Button(ComputerPageWords.cancel) { dismiss() }
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look))
                    .accessibilityIdentifier("delete-computer-cancel")
                Button {
                    guard let confirm = model.confirm else { return }
                    looked = holdings
                    store.deleteComputer(thread: thread, confirm: confirm)
                    sent()
                } label: {
                    BusyLabel(ComputerWords.delete, busy: model.deleting, saying: ComputerPageWords.deleting).frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(kind: .destructivePrimary, look: look))
                .disabled(!model.deletes || Self.refusal(outcome) != nil)
                .accessibilityIdentifier("delete-computer-confirm")
            }
            .padding(.top, Look.Space.xs)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .easesSteps(on: model)
        .fittedSheet(first: DeleteMeasure.first)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .interactiveDismissDisabled(model.deleting)
        .onAppear {
            if store.computerLook?.thread != thread { store.lookAtComputer(thread: thread) }
        }
        .onDisappear {
            store.endLook()
            if Self.refusal(outcome) != nil { store.discard(computerEnd: thread) }
        }
        .onChange(of: store.held(thread: thread)?.computer.state) { _, state in
            if state == .known(.none) { dismiss() }
        }
        .accessibilityIdentifier("delete-computer-sheet")
    }

    /// A delete the server refused, or whose answer never came, in words.
    private static func refusal(_ outcome: CommandOutcome?) -> String? {
        switch outcome {
        case let .refused(words)?: words
        case .unconfirmed?: ComputerWords.notKnownDeleted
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

/// What deleting it loses, line by line as ``ComputerLoss`` says it: a repository's path strong, each kind counted, its first names in
/// the code face, the rest counted small, what Sail cannot see small and apart. Skeleton lines while Sail looks; why it could not,
/// with Look again. It scrolls where it runs long, the sheet no taller than ``DeleteMeasure/list`` for it.
private struct LossList: View {
    let stage: DeleteComputerModel.Stage
    let again: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        switch stage {
        case .looking:
            TouchLoader([.subHead, .list(level: 0, glyph: false), .list(level: 0, glyph: false)], waitsOn: "Waiting for the server", said: ComputerWords.looking)
                .accessibilityIdentifier("delete-computer-looking")
        case let .failed(words):
            VStack(alignment: .leading, spacing: Look.Space.s) {
                Text(words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                Button(ComputerWords.lookAgain, action: again)
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                    .fixedSize()
            }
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
            .accessibilityLabel(ComputerWords.loses)
            .accessibilityValue(lines.map(\.said).joined(separator: ", "))
            .accessibilityIdentifier("delete-computer-loses")
        }
    }
}

private struct LossLine: View {
    let line: ComputerLoss.Line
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
    private static func above(_ line: ComputerLoss.Line) -> Double {
        switch line {
        case .repository, .missing, .notSeen, .unread: Look.Space.m
        case .kind: Look.Space.xs
        default: 0
        }
    }
}

enum DeleteMeasure {
    /// The sheet's height before it is measured: its question, a body of two lines, a look of three and its buttons.
    static let first = 340.0
    /// The most the list stands before it scrolls.
    static let list = 260.0
}
