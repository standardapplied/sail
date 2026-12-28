import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchEditor
import SailTouchLook
import SwiftUI

/// A part of a skill's form a small sheet changes.
enum SkillField: String, Identifiable {
    case name, description

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .name: SkillFormWords.name
        case .description: SkillFormWords.whenToUse
        }
    }
}

/// The cards of a skill's page, top to bottom (drawing `SkillEdit`): someone else's write told, a refusal of the whole, what the last
/// save made; the skill's name, its slug while it is new, when to use it and Every channel; Attached to; The skill. Each part's refusal
/// is said under its card in the server's words.
struct SkillCards: View {
    let draft: SkillDraft
    let store: SessionStore
    let open: () -> Void
    let pick: (SkillField) -> Void
    let attach: () -> Void
    let see: () -> Void
    let useTheirs: () -> Void
    @Environment(\.look) private var look

    private var form: SkillForm {
        draft.form
    }

    var body: some View {
        if form.gone {
            SkillGoneCard().padding(.top, Look.Space.s)
        }
        if let words = deleteRefused {
            TouchCardLines([words]).accessibilityIdentifier("skill-delete-refused")
        }
        if let notice = form.notice {
            SkillNoticeCard(notice: notice, see: see, useTheirs: useTheirs).padding(.top, Look.Space.s)
        }
        if let words = form.refusal(on: nil) {
            TouchCardLines([words]).accessibilityIdentifier("skill-refused")
        }
        if let told = form.told {
            Text(told)
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .padding(.horizontal, TouchCard.lead)
                .padding(.top, Look.Space.s)
                .accessibilityIdentifier("skill-told")
        }
        details.padding(.top, Look.Space.l)
        TouchCardLines([form.refusal(on: .name), form.refusal(on: .slug), form.refusal(on: .description)].compactMap(\.self))
            .accessibilityIdentifier("skill-field-refused")
        spacer
        attached
        skillText
    }

    /// The server's words for a delete of this skill that did not take.
    private var deleteRefused: String? {
        guard let write = store.skillWrites[draft.key], write.kind == .delete, case let .failed(error) = write.outcome else { return nil }
        return SkillFormWords.deleteFailed + " " + SkillFormWords.refusal(error)
    }

    /// The parts may be changed: by one who may write it, while no save is on its way and it is not gone.
    private var changes: Bool {
        form.may.writes && form.step == .editing && !form.gone
    }

    private var details: some View {
        TouchCardGroup(ruleInset: TouchCard.lead) {
            Button { pick(.name) } label: {
                TouchCardRow(SkillFormWords.name, value: form.name.isEmpty ? nil : form.name, opens: form.may.writes, height: TouchCard.line)
            }
            .buttonStyle(TouchCardPress())
            .disabled(!changes)
            .accessibilityIdentifier("skill-name")
            if form.id == nil, !form.slug.isEmpty {
                TouchCardRow(SkillFormWords.slug, value: form.slug, valueTone: .quiet, height: TouchCard.line)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("skill-slug")
            }
            Button { pick(.description) } label: {
                TouchCardRow(SkillFormWords.whenToUse, value: SkillCardsText.oneLine(form.description), opens: form.may.writes, height: TouchCard.line)
            }
            .buttonStyle(TouchCardPress())
            .disabled(!changes)
            .accessibilityIdentifier("skill-description")
            if form.scope == .company { everyChannel }
        }
    }

    @ViewBuilder private var everyChannel: some View {
        if form.may.everyChannel {
            SkillToggleRow(
                title: SkillFormWords.everyChannel, detail: form.autoAttach ? SkillFormWords.everyChannelOn : SkillFormWords.everyChannelOff,
                on: Binding(get: { draft.form.autoAttach }, set: { draft.form.autoAttach = $0 })
            )
            .disabled(!changes)
        } else if form.autoAttach {
            TouchCardRow(SkillFormWords.everyChannel, detail: SkillFormWords.everyChannelOn, height: TouchCard.line)
                .accessibilityElement(children: .combine)
        }
    }

    /// For a company skill made already that the person may attach: an act, Attach to a channel, busy in place while an attach is on
    /// its way and waiting while any other write of the skill is; or, where every channel takes it, that one line. No heading: the wire
    /// lists no skill's channels, so nothing here claims to.
    @ViewBuilder private var attached: some View {
        if form.scope == .company, let id = form.id, form.may.attaches, !form.gone {
            let write = store.skillWrites[SkillKey(.company, id: id)]
            TouchCardGroup(ruleInset: TouchCard.words) {
                if form.base.autoAttach {
                    TouchCardRow(FoundationWords.everyChannel, tone: .quiet, height: TouchCard.line).accessibilityIdentifier("skill-every-channel")
                } else {
                    Button(action: attach) {
                        TouchCardRow(SkillFormWords.attach, height: TouchCard.line) {
                            if Self.attaching(write) { ProgressView().controlSize(.small) } else { TouchCardGlyph(.plus) }
                        }
                    }
                    .buttonStyle(TouchCardPress())
                    .disabled(write?.underWay == true)
                    .accessibilityLabel(Self.attaching(write) ? SkillFormWords.attaching : SkillFormWords.attach)
                    .accessibilityIdentifier("skill-attach")
                }
            }
            if case let .failed(error)? = write?.outcome, Self.isAttach(write?.kind) {
                TouchCardLines([SkillFormWords.refusal(error)]).accessibilityIdentifier("skill-attach-refused")
            }
        }
    }

    private var attachedTop: some View {
        Color.clear.frame(height: TouchCard.headTop)
    }

    @ViewBuilder private var spacer: some View {
        if form.scope == .company, form.id != nil, form.may.attaches, !form.gone {
            attachedTop
        }
    }

    private static func attaching(_ write: SkillWrite?) -> Bool {
        guard let write, write.underWay else { return false }
        return isAttach(write.kind)
    }

    private static func isAttach(_ kind: SkillWrite.Kind?) -> Bool {
        if case .attach? = kind { return true }
        if case .detach? = kind { return true }
        return false
    }

    /// The skill: its Markdown drawn as a document, or what to write where it says nothing yet; Edit, for one who may write it.
    private var skillText: some View {
        VStack(alignment: .leading, spacing: 0) {
            TouchCardHead(SkillFormWords.theSkill)
            if form.gone {
                SkillDocument(content: form.content, edits: false).textSelection(.enabled).accessibilityIdentifier("skill-text")
            } else {
                Button(action: open) {
                    SkillDocument(content: form.content, edits: form.may.writes)
                }
                .buttonStyle(.plain)
                .disabled(!form.may.writes)
                .accessibilityIdentifier("skill-text")
            }
            let lines = [form.refusal(on: .content), Self.textSaid(form)].compactMap(\.self)
            TouchCardLines(lines).accessibilityIdentifier("skill-text-said")
            if form.refusal(on: .content) == nil, let length = form.lengthSaid, form.invalid?.field != .content {
                Text(length)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .padding(.horizontal, TouchCard.lead)
                    .padding(.top, Look.Space.s)
                    .accessibilityIdentifier("skill-length")
            }
        }
    }

    /// The Markdown's own rule broken, once the person changed something: past the server's length, or none for a new skill.
    private static func textSaid(_ form: SkillForm) -> String? {
        guard form.changed, let invalid = form.invalid, invalid.field == .content, form.contentLength > 0 else { return nil }
        return invalid.words
    }
}

/// A skill's Markdown on its card: drawn as a document (the serif title, the body's words), Edit under it for one who may write it;
/// what to write, quiet, where it says nothing yet.
private struct SkillDocument: View {
    let content: String
    let edits: Bool
    @Environment(\.look) private var look

    var body: some View {
        let blocks = MessageBlocks.split(content)
        VStack(alignment: .leading, spacing: MarkdownGap.block) {
            if blocks.isEmpty {
                Text(SkillFormWords.write).sailText(.body).foregroundStyle(Color(look.textTertiary))
            } else {
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in DocumentBlockView(block, first: index == 0).equatable() }
            }
            if edits {
                Text(SkillFormWords.edit).sailText(.body.weighted(.medium)).foregroundStyle(Color(look.textSecondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, TouchCard.lead)
        .padding(.vertical, Look.Space.m)
        .background(Color(look.surface), in: TouchCard.shape)
        .overlay { TouchCard.shape.strokeBorder(Color(look.separator), lineWidth: Look.hairline) }
        .contentShape(TouchCard.shape)
    }
}

/// A card's row with a switch at its end: its title over its quiet line, the switch in the ink.
private struct SkillToggleRow: View {
    let title: String
    let detail: String
    @Binding var on: Bool
    @Environment(\.look) private var look

    var body: some View {
        Toggle(isOn: $on) {
            VStack(alignment: .leading, spacing: TouchCard.between) {
                Text(title).sailText(.body).foregroundStyle(Color(look.text))
                Text(detail).sailText(.small).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Color(look.inverse))
        .padding(.leading, TouchCard.lead)
        .padding(.trailing, TouchCard.trail)
        .padding(.vertical, Look.Space.s)
        .frame(minHeight: TouchCard.row)
        .accessibilityIdentifier("skill-every-channel-switch")
    }
}

/// The skill deleted on the server while its page was open: said on the well, the words kept to be copied.
private struct SkillGoneCard: View {
    @Environment(\.look) private var look

    var body: some View {
        Text(SkillFormWords.deletedElsewhere)
            .sailText(.body.weighted(.medium))
            .foregroundStyle(Color(look.text))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, TouchCard.lead)
            .padding(.vertical, Look.Space.m)
            .background(Color(look.fillWell), in: TouchCard.shape)
            .accessibilityIdentifier("skill-gone")
    }
}

/// Someone else's write of what the person changed, as its card says it: who changed the skill, See theirs and Use theirs.
private struct SkillNoticeCard: View {
    let notice: SkillNotice
    let see: () -> Void
    let useTheirs: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Text(notice.words).sailText(.body.weighted(.medium)).foregroundStyle(Color(look.text)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Look.Space.l) {
                Button(SkillFormWords.seeTheirs, action: see)
                    .sailText(.small.weighted(.medium))
                    .foregroundStyle(Color(look.text))
                    .accessibilityIdentifier("skill-see-theirs")
                Button(SkillFormWords.useTheirs, action: useTheirs)
                    .sailText(.small.weighted(.medium))
                    .foregroundStyle(Color(look.textSecondary))
                    .accessibilityIdentifier("skill-use-theirs")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, TouchCard.lead)
        .padding(.vertical, Look.Space.m)
        .background(Color(look.fillWell), in: TouchCard.shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("skill-notice")
    }
}

/// A text's first line, or nil where it says nothing.
enum SkillCardsText {
    static func oneLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
        return line?.isEmpty == false ? line : nil
    }
}
