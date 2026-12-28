import SailDesign
import SailTouchLook
import SwiftUI

/// One choice a ``ChoiceSheet`` lists: its words, and a quiet line under them where it has one.
public struct ChoiceOption<Choice: Hashable>: Identifiable {
    public let choice: Choice
    public let title: String
    public let detail: String?

    public init(choice: Choice, title: String, detail: String? = nil) {
        self.choice = choice
        self.title = title
        self.detail = detail
    }

    public var id: Choice {
        choice
    }
}

/// A sheet's list to choose from, as the app's pick lists are (a new thread's chooser's family): its title, a search field where there
/// are more than a few, no rules between rows, each row pressed with the shared press, the chosen ones checked and their words strong.
/// One choice puts the sheet away; where several may be chosen (``many``), each is chosen or let go in place. `id` names the sheet,
/// and with `-` and a choice's words after it, that row, for a frame.
public struct ChoiceSheet<Choice: Hashable>: View {
    /// More than this, and the sheet has a search field.
    public static var searchFrom: Int { 8 }

    let title: String
    let options: [ChoiceOption<Choice>]
    let chosen: Set<Choice>
    let many: Bool
    let id: String?
    let choose: (Choice, Bool) -> Void
    @State private var query = ""
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    /// Several may be chosen where `many`: `choose` is told each choice and whether it is now chosen.
    public init(title: String, options: [ChoiceOption<Choice>], chosen: Set<Choice>, many: Bool, id: String? = nil, choose: @escaping (Choice, Bool) -> Void) {
        self.title = title
        self.options = options
        self.chosen = chosen
        self.many = many
        self.id = id
        self.choose = choose
    }

    /// One is chosen, `chosen` checked: `pick` is told the one picked as the sheet goes.
    public init(title: String, options: [ChoiceOption<Choice>], chosen: Choice?, id: String? = nil, pick: @escaping (Choice) -> Void) {
        self.init(title: title, options: options, chosen: Set(chosen.map { [$0] } ?? []), many: false, id: id) { choice, _ in pick(choice) }
    }

    public var body: some View {
        let shown = query.isEmpty ? options : options.filter { $0.title.localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 0) {
            SheetTitle(title)
                .padding(.horizontal, Look.Space.l)
                .padding(.bottom, Look.Space.s)
            if options.count > Self.searchFrom {
                SheetSearch(prompt: "Search", query: $query)
                    .padding(.horizontal, Look.Space.l)
                    .padding(.bottom, Look.Space.s)
            }
            List(shown) { option in row(option) }
                .pickList(on: look.surface)
        }
        .background(Color(look.surface))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier(id ?? "choice-sheet")
    }

    private func row(_ option: ChoiceOption<Choice>) -> some View {
        let on = chosen.contains(option.choice)
        let named = id.map { $0 + "-" + option.title }
        return Button {
            choose(option.choice, !on || !many)
            if !many { dismiss() }
        } label: {
            HStack(spacing: Look.Space.s) {
                VStack(alignment: .leading, spacing: TouchCard.between) {
                    Text(option.title).sailText(on ? .labelStrong : .label).foregroundStyle(Color(look.text)).lineLimit(1)
                    if let detail = option.detail {
                        Text(detail).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: Symbol.check.rawValue)
                    .sailSymbol(.m, weight: .semibold)
                    .foregroundStyle(Color(look.text))
                    .opacity(on ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PickList.inset)
            .padding(.vertical, Look.Space.xs)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
            .contentShape(Rectangle())
        }
        .pickButton(on: look.surface, id: named)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(named ?? option.title)
    }
}

/// A sheet's search field: a glass, the words, a well behind them.
public struct SheetSearch: View {
    let prompt: String
    @Binding var query: String
    @Environment(\.look) private var look

    public init(prompt: String, query: Binding<String>) {
        self.prompt = prompt
        _query = query
    }

    public var body: some View {
        HStack(spacing: Look.Space.s) {
            Image(systemName: Symbol.lens.rawValue)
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
