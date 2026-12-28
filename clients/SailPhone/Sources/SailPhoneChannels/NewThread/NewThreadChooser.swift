import SailAPI
import SailDesign
import SailPhoneSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What a new thread's chip opens: a short sheet that lists the choices with the current one checked, and searches them where there
/// are more than a few. The list is lazy, so hundreds of channels are as quick as five. Choosing puts the sheet away.
struct NewThreadChooser<Item: Identifiable, Row: View>: View {
    /// More than this, and the sheet has a search field.
    static var searchFrom: Int { 8 }

    let title: String
    let prompt: String
    let items: [Item]
    let matches: (Item, String) -> Bool
    let isChosen: (Item) -> Bool
    let choose: (Item) -> Void
    @ViewBuilder let row: (Item, Bool) -> Row
    @State private var query = ""
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shown = query.isEmpty ? items : items.filter { matches($0, query) }
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(title)
                .padding(.horizontal, Look.Space.l)
                .padding(.bottom, Look.Space.s)
            if items.count > Self.searchFrom {
                SearchLine(prompt: prompt, query: $query)
                    .padding(.horizontal, Look.Space.l)
                    .padding(.bottom, Look.Space.s)
            }
            List(shown) { item in
                let chosen = isChosen(item)
                Button {
                    choose(item)
                    dismiss()
                } label: {
                    ChooserLine(chosen: chosen) { row(item, chosen) }
                }
                .pickButton(on: look.surface, id: "pick-\(item.id)")
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
            .pickList(on: look.surface)
        }
        .background(Color(look.surface))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
    }
}

/// A chooser's row: what it lists, and the checkmark at its end where it is the one chosen (its place held where it is not).
private struct ChooserLine<Content: View>: View {
    let chosen: Bool
    @ViewBuilder let content: Content
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.s) {
            content
            Spacer(minLength: 0)
            Image(systemName: "checkmark")
                .sailSymbol(.m, weight: .semibold)
                .foregroundStyle(Color(look.text))
                .opacity(chosen ? 1 : 0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, PickList.inset)
        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A sheet's search field: a glass, the words, a well behind them.
private struct SearchLine: View {
    let prompt: String
    @Binding var query: String
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.s) {
            Image(systemName: "magnifyingglass")
                .sailSymbol(.m)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            TextField(prompt, text: $query)
                .sailText(.label)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
        }
        .padding(.horizontal, Look.Space.m)
        .padding(.vertical, Look.Space.s)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.panel))
    }
}

/// A channel as a chooser's row: `#` in the secondary ink, then its name, strong where it is the one chosen.
struct ChannelChoiceRow: View {
    let name: String
    let chosen: Bool
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.s) {
            Text("#").sailText(.label).foregroundStyle(Color(look.textSecondary)).accessibilityHidden(true)
            Text(name).sailText(chosen ? .labelStrong : .label).foregroundStyle(Color(look.text)).lineLimit(1)
        }
    }
}

/// Who may answer a new thread, as the agent chooser lists them: each of the channel's agents, or no agent at all where the channel
/// has no default (nobody answers until someone is mentioned).
struct AgentChoice: Identifiable {
    let member: Member?
    let isDefault: Bool

    var id: String { member?.id ?? "" }
}

/// An agent as a chooser's row: its face, its name, strong where it answers, and "Default" after the channel's own.
struct AgentChoiceRow: View {
    let choice: AgentChoice
    let chosen: Bool
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.s) {
            if let member = choice.member {
                PeopleFaceView(face: member.face, side: Look.Size.tileM)
            } else {
                Image(systemName: "person.slash")
                    .sailSymbol(.m)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: Look.Size.tileM, height: Look.Size.tileM)
                    .accessibilityHidden(true)
            }
            Text(choice.member?.name ?? NewThreadWords.noOne).sailText(chosen ? .labelStrong : .label).foregroundStyle(Color(look.text)).lineLimit(1)
            if choice.isDefault {
                Text(NewThreadWords.defaultMark).sailText(.small).foregroundStyle(Color(look.textSecondary))
            }
        }
    }
}
