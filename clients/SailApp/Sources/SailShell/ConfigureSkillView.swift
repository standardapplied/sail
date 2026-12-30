import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// What the drive and VoiceOver find a skill's page and form by.
package enum SkillIDs {
    package static let edit = "configure.skill.edit", delete = "configure.skill.delete", refusal = "configure.skill.refusal"
    package static let attach = "configure.skill.attach", channels = "configure.skill.channels", history = "configure.skill.history"
    package static let rollBack = "configure.skill.rollback", versionText = "configure.skill.version.text"
    package static let whose = "configure.skill.form.whose", name = "configure.skill.form.name", summary = "configure.skill.form.summary"
    package static let everyChannel = "configure.skill.form.every", text = "configure.skill.form.text", tabs = "configure.skill.form.tabs"
    package static let notice = "configure.skill.form.notice", useTheirs = "configure.skill.form.theirs", previewed = "configure.skill.form.preview"

    /// A channel's row on a skill's page, and its Detach; a version's row in its history.
    package static func channel(_ id: String) -> String {
        "configure.skill.channel.\(id)"
    }

    package static func detach(_ id: String) -> String {
        "configure.skill.detach.\(id)"
    }

    package static func version(_ number: Int) -> String {
        "configure.skill.version.\(number)"
    }
}

/// The crumb of a page opened over Skills: Skills, which goes back to its list.
@MainActor
private func skillsCrumb(_ configure: ConfigureModel) -> Kit.PlaceLine.Crumb {
    Kit.PlaceLine.Crumb(FoundationWords.skills, identifier: ShellIDs.configureCrumb) { configure.backToList() }
}

/// What a page of Skills says while its skill is not held: its list being read, the server's words where it could not be with Try
/// again, or that the skill is gone.
private struct SkillUnread: View {
    let state: SkillPageModel.State?
    let pages: ConfigurePages

    var body: some View {
        switch state {
        case let .failed(words, again)?:
            PageNotice(title: FoundationWords.unread(FoundationWords.skills), words: words, failed: true, action: again ? FoundationWords.tryAgain : nil, press: pages.readAgain)
        case .gone?:
            PageNotice(title: FoundationWords.skillGone, words: FoundationWords.skillGoneSaid)
        case .reading?, .shown?, nil:
            Kit.Loader(
                Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: FoundationWords.reading(FoundationWords.skills),
                identifier: ShellIDs.configureLoader(.skills)
            )
        }
    }
}

/// One skill's page over Skills (``SkillPageModel``, ``SkillPageActs``): Skills › its name in the header with whose it is after it,
/// and at the header's end, only for one who may write it, Delete (a destructive that is never filled, asked first on a sheet that
/// says which channels lose it, busy in place) and Edit, which opens its form. Under the header what it is for, Every channel takes
/// it where it attaches by itself, what it says to an agent drawn as the conversation draws Markdown, and its version, when it last
/// changed and who changed it; then the channels it is attached to, each with Detach, and Attach to a channel, for one who may; then
/// its history, a row a version with who made it and when, each opening what it said (``SkillVersionView``). ↑ and ↓ walk the
/// versions, Return opens one. One deleted says so. Escape, or its crumb, goes back to Skills.
struct SkillPageView: View {
    let pages: ConfigurePages
    let configure: ConfigureModel
    @State private var keyed: String?
    @State private var attaching = false
    @Environment(\.look) private var look

    var body: some View {
        if let version = pages.skills.version {
            SkillVersionView(version: version, skills: pages.skills, labels: pages.labels)
        } else {
            page
        }
    }

    private var page: some View {
        let skill = pages.skill, skills = pages.skills, acts = skill?.state == .shown ? skills.acts : nil
        let versions = acts?.history.rows.map { String($0.id) } ?? []
        return PageFrame(skill?.name.isEmpty == false ? skill?.name ?? "" : FoundationWords.skills, detail: acts?.kind ?? "", crumb: skillsCrumb(configure)) {
            if let acts, acts.writes, let id = configure.opened?.id {
                Kit.Button(acts.deleting ? SkillFormWords.deleting : SkillFormWords.delete, kind: .destructive, size: .small, busy: acts.deleting, action: skills.askDelete)
                    .disabled(acts.waits && !acts.deleting)
                    .allowsHitTesting(!acts.deleting)
                    .accessibilityIdentifier(SkillIDs.delete)
                Kit.Button(SkillFormWords.edit, size: .small) { configure.open(.edit(id)) }
                    .disabled(acts.deleting)
                    .accessibilityIdentifier(SkillIDs.edit)
            }
        } content: {
            if let skill, skill.state == .shown {
                shown(skill, acts)
            } else {
                SkillUnread(state: skill?.state, pages: pages)
            }
        }
        .openedPageKeys(configure, ids: versions, keyed: $keyed) { id in
            if let number = Int(id) { skills.open(version: number) }
        }
        .accessibilityIdentifier(ShellIDs.configureOpened(.skills))
    }

    @ViewBuilder private func shown(_ skill: SkillPageModel, _ acts: SkillPageActs?) -> some View {
        if skill.description != nil || skill.auto || acts?.refusal != nil {
            VStack(alignment: .leading, spacing: Look.Space.s) {
                if let description = skill.description {
                    Text(description).font(.interface(.body)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                }
                if skill.auto {
                    Text(FoundationWords.everyChannel).font(.interface(.small)).foregroundStyle(Color(look.textTertiary))
                }
                if let refusal = acts?.refusal {
                    Kit.InlineError(refusal).accessibilityIdentifier(SkillIDs.refusal)
                }
            }
            .accessibilityElement(children: .contain)
        }
        if let content = skill.content {
            MarkdownBlocks(markdown: content, look: look, labels: pages.labels)
                .accessibilityIdentifier(ShellIDs.configureSkillContent)
        }
        if let version = skill.version {
            Text(version)
                .font(.interface(.small))
                .foregroundStyle(Color(look.textTertiary))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(ShellIDs.configureSkillVersion)
        }
        if let acts {
            if let channels = acts.channels { attached(channels, waits: acts.waits) }
            history(acts.history)
        }
    }

    /// The channels it is attached to, a row a channel with Detach at its end for one who may, busy in place; under them Attach to
    /// a channel, which opens the person's other channels in the kit's menu. No row is drawn where it is attached to none.
    private func attached(_ channels: SkillPageActs.Channels, waits: Bool) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            if !channels.rows.isEmpty {
                PageSection(SkillFormWords.attachedTo, count: channels.rows.count) {
                    ForEach(channels.rows) { row in
                        PageRow(row.title) {
                            if channels.attaches {
                                Kit.Button(row.detaching ? SkillFormWords.detaching : SkillFormWords.detach, kind: .quiet, size: .small, busy: row.detaching) {
                                    pages.skills.detach(row.id)
                                }
                                .disabled(waits && !row.detaching)
                                .allowsHitTesting(!row.detaching)
                                .accessibilityIdentifier(SkillIDs.detach(row.id))
                            }
                        }
                        .accessibilityIdentifier(SkillIDs.channel(row.id))
                    }
                }
            }
            if !channels.offered.isEmpty {
                Kit.Button(channels.attaching ? SkillFormWords.attaching : SkillFormWords.attach, size: .small, chevron: !channels.attaching, busy: channels.attaching) {
                    attaching = true
                }
                .kitMenu(isPresented: $attaching, from: .popUp, items: channels.offered.map { .row(MenuChoice($0.id, $0.title)) }) { pages.skills.attach($0) }
                .disabled(waits && !channels.attaching)
                .allowsHitTesting(!channels.attaching)
                .accessibilityIdentifier(SkillIDs.attach)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SkillIDs.channels)
    }

    /// Its versions, newest first, the skill's current one saying so: skeleton rows while they are read, the server's words with
    /// Try again where they could not be.
    @ViewBuilder private func history(_ history: SkillHistory) -> some View {
        switch history.state {
        case .reading:
            PageSection(SkillFormWords.history) {
                Kit.Loader(Array(repeating: .page(glyph: false), count: 2), waitsOn: FoundationWords.waitingOn, said: SkillFormWords.readingHistory, identifier: SkillIDs.history)
            }
        case let .failed(words, again):
            VStack(alignment: .leading, spacing: Look.Space.s) {
                Eyebrow(SkillFormWords.history)
                Kit.InlineError(SkillFormWords.historyUnread, remedy: words)
                if again { Kit.Button(FoundationWords.tryAgain, size: .small, action: pages.skills.readHistoryAgain) }
            }
        case .listed:
            if !history.rows.isEmpty {
                PageSection(SkillFormWords.history, count: history.rows.count) {
                    ForEach(history.rows) { row in
                        Kit.ListRow(
                            row.title, detail: row.detail, accessory: row.current ? .word(SkillFormWords.current) : .none, selected: keyed == String(row.id), main: true,
                            press: { pages.skills.open(version: row.id) }
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel([row.title, row.detail, row.current ? SkillFormWords.current : nil].compactMap(\.self).joined(separator: ", "))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier(SkillIDs.version(row.id))
                    }
                }
                .accessibilityIdentifier(SkillIDs.history)
            }
        }
    }
}

/// One version of a skill, opened from its history over the skill's page (``SkillVersionShown``): the skill's name as the crumb back
/// to its page, "Version 2" with who made it and when after it, and at the header's end, for one who may write the skill and a
/// version that is not its current one, Roll back to this version, asked first in words that say the version it becomes, busy in
/// place. Under the header why the last roll back was refused, in the server's words; then its name and line as they were then, and
/// its text drawn as the conversation draws Markdown. Escape, or its crumb, goes back to the skill's page.
private struct SkillVersionView: View {
    let version: SkillVersionShown
    let skills: ConfigureSkills
    let labels: LabelFont?
    @FocusState private var focused: Bool
    @Environment(\.look) private var look

    var body: some View {
        let page = version.page
        PageFrame(page?.title ?? SkillFormWords.version(version.number), detail: page?.detail ?? "", crumb: crumb) {
            if let page, page.rollsBack {
                Kit.Button(version.rolling ? SkillFormWords.rollingBack : SkillFormWords.rollBack, size: .small, busy: version.rolling, action: skills.askRollBack)
                    .disabled(version.waits && !version.rolling)
                    .allowsHitTesting(!version.rolling)
                    .accessibilityIdentifier(SkillIDs.rollBack)
            }
        } content: {
            if let page {
                said(page)
            } else {
                Kit.Loader(Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: SkillFormWords.readingHistory, identifier: SkillIDs.history)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.escape) { skills.closeVersion() ? .handled : .ignored }
        .accessibilityIdentifier(ShellIDs.configureOpened(.skills))
    }

    private var crumb: Kit.PlaceLine.Crumb {
        Kit.PlaceLine.Crumb(version.skill, identifier: ShellIDs.configureCrumb) { skills.closeVersion() }
    }

    @ViewBuilder private func said(_ page: SkillVersionPage) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            if let refusal = version.refusal {
                Kit.InlineError(refusal).accessibilityIdentifier(SkillIDs.refusal)
            }
            Text(page.name).font(.interface(.labelStrong)).foregroundStyle(Color(look.text))
            if let description = page.description {
                Text(description).font(.interface(.body)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            }
            Text(SkillFormWords.textAlone).font(.interface(.small)).foregroundStyle(Color(look.textTertiary))
        }
        .accessibilityElement(children: .contain)
        MarkdownBlocks(markdown: page.text, look: look, labels: labels).accessibilityIdentifier(SkillIDs.versionText)
    }
}

/// A skill's form as a page over Skills (``SkillEditor``, ``SkillForm``): Skills › New skill, or the skill's name › Edit, with Cancel
/// and the ink Create skill or Save at the header's end, busy in place, off until something changed that may be saved. A new skill
/// asks whose it is where the person may make either; then its name (a new one's slug under it), the line that says when to use it,
/// and for a company skill an admin writes whether every channel takes it. Then the skill itself, which is the main thing: its
/// Markdown in the mono face in a text area that takes the height the page has left, with how much of the server's length it uses
/// once that is near; Preview shows it as an agent's words are drawn. A refusal the server names a part for is said under that part,
/// any other over the form. Someone else's change to a part the person changed too is told over the form, with their version to
/// read beside the person's own and Use theirs; saving then asks before it replaces theirs. One deleted meanwhile says so, its words
/// kept to copy. One who may not write the skill, brought here by Back, reads it and changes nothing.
struct SkillFormView: View {
    @Bindable var editor: SkillEditor
    let pages: ConfigurePages
    let configure: ConfigureModel
    @Environment(\.look) private var look

    var body: some View {
        if let form = editor.form {
            page(form)
        } else {
            let editing = configure.opened.flatMap { $0 == .new ? nil : $0 }
            PageFrame(editing == nil ? SkillFormWords.newSkill : FoundationWords.skills, crumb: skillsCrumb(configure)) {
                if editing != nil { SkillUnread(state: pages.skill?.state, pages: pages) }
            }
            .openedPageKeys(configure)
            .accessibilityIdentifier(ShellIDs.configureOpened(.skills))
        }
    }

    /// Where Cancel and the crumb go: a new skill's to the list, an open skill's to its page; either asks first where there is
    /// something to lose.
    private func back(_ form: SkillForm) {
        if let id = form.id { configure.open(.row(id)) } else { configure.backToList() }
    }

    private func page(_ form: SkillForm) -> some View {
        let new = form.id == nil
        let acts = FormActs(
            new ? SkillFormWords.createSkill : SkillFormWords.save, busy: editor.busy ? (new ? SkillFormWords.creating : SkillFormWords.saving) : nil,
            enabled: form.saves, cancel: FormWords.cancel, submit: editor.submit, cancelled: { back(form) }
        )
        let crumb = new ? skillsCrumb(configure) : Kit.PlaceLine.Crumb(form.base.name, identifier: ShellIDs.configureCrumb) { back(form) }
        let refusal = form.gone ? SkillFormWords.deletedElsewhere : form.refusal(on: nil)
        return FormPage(new ? SkillFormWords.newSkill : SkillFormWords.edit, crumb: crumb, acts: acts, refusal: refusal, fills: true) {
            Kit.FormSection {
                if let notice = form.notice {
                    Kit.Banner(title: notice.words) {
                        Kit.Button(SkillFormWords.useTheirs, size: .small, action: editor.askUseTheirs).accessibilityIdentifier(SkillIDs.useTheirs)
                    }
                    .accessibilityIdentifier(SkillIDs.notice)
                }
                if new, editor.makes.count > 1 {
                    Kit.FormField(SkillFormWords.whose, helper: form.scope == .company ? SkillFormWords.forCompany : SkillFormWords.forYou) {
                        Kit.Segmented(SkillFormWords.whose, editor.makes.map { (value: $0, title: $0 == .company ? SkillFormWords.companySkill : SkillFormWords.yourSkill) }, chosen: $editor.scope)
                            .accessibilityIdentifier(SkillIDs.whose)
                    }
                }
                Kit.TextField(
                    SkillFormWords.name, text: $editor.name, placeholder: SkillFormWords.namePrompt, helper: new && !form.slug.isEmpty ? SkillFormWords.slugSaid(form.slug) : nil,
                    error: form.refusal(on: .name) ?? form.refusal(on: .slug), takesKeys: new, id: SkillIDs.name
                )
                Kit.TextField(
                    SkillFormWords.whenToUse, text: $editor.summary, placeholder: SkillFormWords.whenPrompt, error: form.refusal(on: .description), id: SkillIDs.summary
                )
                if form.may.everyChannel {
                    Kit.Switch(
                        SkillFormWords.everyChannel, helper: form.autoAttach ? SkillFormWords.everyChannelOn : SkillFormWords.everyChannelOff, on: $editor.everyChannel,
                        id: SkillIDs.everyChannel
                    )
                }
            }
            .disabled(!form.may.writes)
            Kit.FormSection(SkillFormWords.theSkill) { text(form) }
        }
        .accessibilityIdentifier(ShellIDs.configureOpened(.skills))
    }

    /// The skill's Markdown: Preview and Raw as a file's are, and Their version while someone else's change is told.
    @ViewBuilder private func text(_ form: SkillForm) -> some View {
        let shows: [(SkillEditor.Shows, String)] = [(.preview, SkillFormWords.preview), (.raw, SkillFormWords.raw)] + (form.notice == nil ? [] : [(.theirs, SkillFormWords.theirVersion)])
        let chosen = Binding(get: { editor.shows.rawValue }, set: { id in SkillEditor.Shows(rawValue: id).map { editor.chosen = $0 } })
        Kit.Tabs(shows.map { Kit.Tabs.Tab($0.0.rawValue, $0.1) }, chosen: chosen).accessibilityIdentifier(SkillIDs.tabs)
        switch editor.shows {
        case .preview: read(form.content)
        case .theirs: read(form.notice?.theirs.content ?? "")
        case .raw:
            Kit.TextArea(
                text: $editor.text, placeholder: SkillFormWords.write, helper: form.lengthSaid, error: form.refusal(on: .content) ?? form.textSaid, code: true,
                fills: true, id: SkillIDs.text
            )
            .disabled(!form.may.writes)
        }
    }

    /// Markdown to read, drawn as the skill's page draws it, in the room the text area would take; what to write, quiet, where it
    /// says nothing yet.
    private func read(_ markdown: String) -> some View {
        Group {
            if markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(SkillFormWords.write).font(.interface(.body)).foregroundStyle(Color(look.textTertiary))
            } else {
                MarkdownBlocks(markdown: markdown, look: look, labels: pages.labels)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier(SkillIDs.previewed)
    }
}
