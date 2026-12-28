import SailDesign
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The measures of an agent's row: its tile a row's tile, as People and agents draws an agent, a row's gap to the name; at least a
/// two-line row's height; the room above and below it.
enum AgentRowMeasure {
    static let face = Look.Size.railTile
    static let faceGap = Look.Space.m
    static let height = Look.Size.rowTwoLine
    static let padding = Look.Space.xs
}

/// An agent's tile as the app draws agents everywhere (People and agents, the pile): a company agent's square with its name's
/// initials, a coding agent's with its program's mark.
struct AgentFaceView: View {
    let face: AgentFace
    var side = AgentRowMeasure.face

    var body: some View {
        switch face {
        case let .company(letters): AgentMark(letters: letters, side: side)
        case let .harness(harness, name):
            let mark = ProgramMark.of(harness: harness)
            if mark == .shell { AgentMark(name: name, side: side) } else { AgentMark(mark: mark, side: side) }
        }
    }
}

/// A row of the Agents page: the agent's tile, its name over its one line, and at its end the quiet fact (when it runs next, how long
/// it has worked), its last run's mark, or what it offers (Resume, Sign in), the server's refusal under the line in its words. A
/// company agent's row opens its page; a coding agent's opens nothing. One element to VoiceOver, its offer a named action.
struct AgentRowView: View {
    let row: AgentsPanelModel.Row
    let still: StillShown
    let act: (AgentsPanelModel.Row) -> Void
    /// Lets go of the server's refusal said under it.
    let dismiss: () -> Void
    let open: () -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.agentSignIns) private var signIns

    var body: some View {
        HStack(spacing: AgentRowMeasure.faceGap) {
            AgentFaceView(face: row.face)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                if let detail = row.detail {
                    Text(detail)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                }
                if let refusal = row.refusal { RefusalLine(words: refusal, dismiss: dismiss).claimsTouch() }
                if case let .signIn(harness, _)? = row.offer { SignInLine(harness: harness) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
            if row.opens, row.offer == nil {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, AgentRowMeasure.padding)
        .frame(minHeight: AgentRowMeasure.height)
        .contentShape(Rectangle())
        .rowPress(id: "agent-row-\(row.id)", opens: row.opens)
        .onTapGesture { open() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.said)
        .accessibilityAddTraits(row.opens ? .isButton : [])
        .accessibilityAction { if row.opens { open() } }
        .accessibilityActions {
            if row.refusal != nil { Button(AgentWords.dismiss, action: dismiss) }
            if case .resume? = row.offer, !row.busy { Button(AgentWords.resume) { act(row) } }
            if case let .signIn(harness, named)? = row.offer, let signIns {
                Button(SignInWords.spoken(named, standing: signIns.standing(of: harness, in: nil))) {
                    signIns.signIn(to: harness, named: named, thread: nil, host: .app, still: { [still] in still.shown }, opened: {})
                }
            }
        }
        .accessibilityIdentifier("agent-row-\(row.id)")
    }

    @ViewBuilder private var trailing: some View {
        switch row.offer {
        case .resume?:
            HStack(spacing: Look.Space.s) {
                if let mark = row.mark { StatusGlyphView(glyph: mark.glyph, side: StatusGlyph.least) }
                RowButton(AgentWords.resume, busy: row.busy, saying: AgentWords.resuming) { act(row) }
                    .accessibilityIdentifier("agent-resume-\(row.id)")
            }
        case let .signIn(harness, named)?:
            SignInButton(harness: harness, named: named, still: still)
        case nil:
            HStack(spacing: Look.Space.s) {
                if let mark = row.mark { StatusGlyphView(glyph: mark.glyph, side: StatusGlyph.least) }
                if let trailing = row.trailing {
                    Text(trailing)
                        .sailText(.micro)
                        .monospacedDigit()
                        .foregroundStyle(Color(look.textSecondary))
                }
            }
            .fixedSize()
        }
    }
}
