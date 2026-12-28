import SailAPI
import SailDesign
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What a pick sheet of the edit page chooses: its home channel, the channels it reads the knowledge of or posts in, what it asks
/// before; and, on Advanced, where it runs and its engine.
enum AgentPick: String, Equatable, Sendable {
    case home, reads, posts, asks, runsIn, engine
}

/// A field the edit page asks on a sheet of its own: its name, what it is asked each run, its spend a day, a run's budget, its model,
/// its check.
enum AgentFieldAsk: String, Equatable, Sendable {
    case name, prompt, dailyBudget, budget, model, precheck
}

/// A row of a card of the edit page: its title, its value at its end in the quiet ink (cut before the title ever is), a chevron, the
/// whole row the target; busy, a small spinner where the chevron stands.
struct AgentRow: View {
    let title: String
    let value: String?
    var busy = false
    let action: () -> Void

    init(_ title: String, value: String?, busy: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.value = value
        self.busy = busy
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .trailing) {
                TouchCardRow(title, value: value, opens: !busy, height: TouchCard.line)
                if busy {
                    ProgressView().controlSize(.mini).padding(.trailing, TouchCard.trail)
                }
            }
        }
        .buttonStyle(TouchCardPress())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "")
        .accessibilityAddTraits(.isButton)
    }

    /// The first line of words, for a row's value.
    static func firstLine(_ words: String) -> String? {
        let line = words.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces)
        return line?.isEmpty == false ? line : nil
    }
}

/// A trigger's row: its kind's glyph, its sentence and the quiet line under it, a chevron; busy while its write is on its way.
struct AgentTriggerRowView: View {
    let row: AgentTriggerRow
    let line: (title: String, detail: String?)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .trailing) {
                TouchCardRow(line.title, detail: line.detail, opens: !row.busy) { TouchCardGlyph(Self.glyph(row.draft.kind)) }
                if row.busy { ProgressView().controlSize(.mini).padding(.trailing, TouchCard.trail) }
            }
        }
        .buttonStyle(TouchCardPress())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([line.title, line.detail].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("agent-trigger")
    }

    static func glyph(_ kind: RoutineTrigger.Kind) -> Symbol {
        switch kind {
        case .schedule: .calendar
        case .event: .bolt
        case .webhook: .webhook
        case .manual: .byHand
        }
    }
}

/// The server's words for what it refused, each in the error ink, lined up with a card's words under it.
struct AgentRefusals: View {
    let lines: [String]
    @Environment(\.look) private var look

    init(_ lines: [String]) {
        self.lines = lines
    }

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: TouchCard.between) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, words in
                    Text(words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, TouchCard.lead)
            .padding(.top, Look.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("agent-refused")
        }
    }
}

/// A line under the bar in a well: another person's change, quiet, with a close that lets it go; or the server's refusal of the
/// agent's save, in the error ink.
struct AgentNotice: View {
    enum Tone {
        case quiet, refused
    }

    let words: String
    let tone: Tone
    let dismiss: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.xs) {
            Text(words)
                .sailText(.small)
                .foregroundStyle(tone == .quiet ? Color(look.textSecondary) : Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: Symbol.close.rawValue)
                        .sailSymbol(.xs, weight: .semibold)
                        .foregroundStyle(Color(look.textTertiary))
                        .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tip(AgentWords.dismiss)
                .accessibilityLabel(AgentWords.dismiss)
            }
        }
        .padding(.leading, Look.Space.m)
        .padding(.vertical, dismiss == nil ? Look.Space.m : 0)
        .padding(.trailing, dismiss == nil ? Look.Space.m : 0)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// The edit page's More, the thread's menu card's family: its name over its home channel, and Delete agent (asked first once the card
/// is gone).
struct AgentMoreMenu: View {
    let name: String
    let detail: String?
    let deleting: Bool
    let close: () -> Void
    let delete: () -> Void

    var body: some View {
        TouchMenuCard(
            title: name, detail: detail,
            groups: [[TouchMenuItem(id: "delete", symbol: .trash, title: deleting ? AgentFormWords.deleting : AgentFormWords.deleteAgent)]],
            close: close, act: { _ in }, pick: { _ in delete() }
        )
        .accessibilityIdentifier("agent-edit-menu")
    }
}

/// A switch on a card's row, its title before it: on, the ink.
struct AgentSwitchRow: View {
    let title: String
    var detail: String?
    @Binding var on: Bool
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: TouchCard.gap) {
            VStack(alignment: .leading, spacing: TouchCard.between) {
                Text(title).sailText(.body).foregroundStyle(Color(look.text)).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).sailText(.small).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: $on)
                .labelsHidden()
                .tint(Color(look.inverse))
        }
        .padding(.horizontal, TouchCard.lead)
        .padding(.vertical, Look.Space.s)
        .frame(maxWidth: .infinity, minHeight: TouchCard.line, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
