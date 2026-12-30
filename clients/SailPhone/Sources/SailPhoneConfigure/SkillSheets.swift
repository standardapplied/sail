import SailAPI
import SailDesign
import SailPanels
import SailTouchEditor
import SailTouchLook
import SwiftUI

/// A skill's name or its line, changed on a fitted sheet: its title, the field focused with what it holds, and Done, the primary,
/// which gives the words to the form (nothing is sent: the page's check saves) only where the person typed something else; where the
/// part moved while the sheet was up (someone else's write taken), the form tells their change rather than overwrite it unseen. Its
/// line may run to five lines, its room held from the first frame so the sheet never jumps.
struct SkillFieldSheet: View {
    let field: SkillField
    let draft: SkillDraft
    @State private var typed: String
    /// What the part held as the sheet opened.
    private let opened: String
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    init(field: SkillField, draft: SkillDraft) {
        self.field = field
        self.draft = draft
        let held = field == .name ? draft.form.name : draft.form.description
        opened = held
        _typed = State(initialValue: held)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(field.title).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
            TextField(field == .name ? SkillFormWords.namePrompt : SkillFormWords.whenPrompt, text: $typed, axis: field == .name ? .horizontal : .vertical)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .lineLimit(field == .name ? 1 : 5, reservesSpace: field == .description)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(done)
                .padding(.horizontal, Look.Space.m)
                .padding(.vertical, Look.Space.s)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .accessibilityLabel(field.title)
                .accessibilityIdentifier("skill-field")
            if field == .name, draft.form.id == nil {
                let slug = SkillForm.slug(from: typed)
                Text(slug.isEmpty ? " " : SkillFormWords.slug + ": " + slug)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .accessibilityHidden(slug.isEmpty)
                    .accessibilityIdentifier("skill-field-slug")
            }
            Button(action: done) {
                Text(MarkdownWords.done).frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(kind: .primary, look: look))
            .accessibilityIdentifier("skill-field-done")
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .sailSheet(.fitted(first: 220))
        .onAppear { focused = true }
        .accessibilityIdentifier("skill-field-sheet")
    }

    private func done() {
        draft.form.set(field == .name ? .name : .description, to: typed, openedOn: opened)
        dismiss()
    }
}

/// Attach to a channel: the person's channels by name, as a pick list on the sheet's ground; one picked is attached by the page, which
/// says so with a toast and Undo. A person in no channel is told so.
struct SkillAttachSheet: View {
    /// The channels by name, put in order once as the sheet is made.
    let sorted: [Channel]
    let pick: (Channel) -> Void
    @Environment(\.look) private var look

    init(channels: [Channel], pick: @escaping (Channel) -> Void) {
        sorted = channels.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        self.pick = pick
    }

    var body: some View {
        NavigationStack {
            List {
                if sorted.isEmpty {
                    Text(SkillFormWords.noChannels).sailText(.small).foregroundStyle(Color(look.textSecondary)).pickRow(on: look.surface)
                }
                ForEach(sorted, id: \.id) { channel in
                    Button { pick(channel) } label: {
                        Text(FoundationWords.channel(channel.name))
                            .sailText(.body)
                            .foregroundStyle(Color(look.text))
                            .padding(.horizontal, PickList.inset)
                            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .pickButton(on: look.surface, id: "skill-attach-" + channel.id)
                    .accessibilityIdentifier("skill-attach-" + channel.id)
                }
            }
            .pickList(on: look.surface)
            .navigationTitle(SkillFormWords.chooseChannel)
            .navigationBarTitleDisplayMode(.inline)
        }
        .sailSheet(.tall)
        .accessibilityIdentifier("skill-attach-sheet")
    }
}

/// What the one who composes the app asks a skill's pages to open with, for frames: words typed into the form, the check pressed, the
/// attach pick up, the delete or the roll back asked, the text opened, the name's sheet up. The app itself asks nothing.
public struct SkillLaunch: Equatable, Sendable {
    public var name: String?
    public var description: String?
    public var text: String?
    public var saves = false
    public var attaching = false
    public var deleting = false
    public var editsText = false
    public var names = false
    public var rollsBack = false
    public var replaces = false
    /// The page attaches the skill to this channel as it opens, as a pick does.
    public var attachesTo: String?
    /// The page deletes the skill as it opens, as Delete confirmed does.
    public var deletes = false
    /// The line's sheet is up as the page opens.
    public var describes = false

    public init() {}

    /// The words asked typed into `draft`'s form.
    @MainActor
    func type(into draft: SkillDraft) {
        if let name { draft.form.name = name }
        if let description { draft.form.description = description }
        if let text {
            draft.form.touch()
            draft.form.typed(text)
        }
    }
}

/// The key of a page that shows someone else's version of a skill, over the skill's page: "theirs:" and the skill's id.
enum SkillTextKey {
    private static let prefix = "theirs:"

    static func theirs(_ id: String) -> String {
        prefix + id
    }

    /// The skill whose other version `key` shows; nil for a key of the skill's own text.
    static func theirsOf(_ key: String) -> String? {
        key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil
    }
}
