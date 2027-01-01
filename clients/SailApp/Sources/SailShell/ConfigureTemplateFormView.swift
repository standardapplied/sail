import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession
import SwiftUI

/// The form that makes a template, or changes one (``TemplateForm``): its name, its short name while it is new, its description, the
/// repositories it clones and the size it gives a sandbox. The server's refusal of a field stands under it, any other over the form;
/// a change made by someone else meanwhile is told over it, with Start over.
struct TemplateFormView: View {
    let pages: ConfigurePages
    let configure: ConfigureModel
    let new: Bool

    private var templates: ConfigureTemplates {
        pages.templates
    }

    var body: some View {
        let form = new ? templates.list?.form : templates.page?.form
        if let form {
            page(form)
        } else {
            PageFrame(new ? NamedTemplateWords.newTemplate : NamedTemplateWords.change, crumb: configure.crumb) {
                if let words = new ? templates.list?.standingUnread : templates.page?.page.standingUnread { PageNote(words: words) }
                if !new {
                    OpenedRead(
                        state: templates.page?.page.state == .shown ? nil : templates.page?.page.state, loader: ShellIDs.configureLoader(.templates),
                        reading: NamedTemplateWords.readingTemplate, unread: NamedTemplateWords.unreadTemplate, gone: (NamedTemplateWords.gone, NamedTemplateWords.goneSaid),
                        again: { templates.page?.tryAgain() }
                    ) {}
                }
            }
            .openedPageKeys(configure)
        }
    }

    /// An edit of the form shown, handed to the model that holds it.
    private func edit(_ change: (inout TemplateForm) -> Void) {
        if new {
            guard var form = templates.list?.form else { return }
            change(&form)
            templates.list?.form = form
        } else {
            guard var form = templates.page?.form else { return }
            change(&form)
            templates.page?.form = form
        }
    }

    private func bound(_ form: TemplateForm, _ path: WritableKeyPath<TemplateForm, String>) -> Binding<String> {
        Binding(get: { form[keyPath: path] }, set: { typed in edit { $0[keyPath: path] = typed } })
    }

    private func page(_ form: TemplateForm) -> some View {
        let acts = FormActs(
            new ? NamedTemplateWords.create : NamedTemplateWords.saveChanges,
            busy: form.underWay ? NamedTemplateWords.underWay(new ? .create(NewTemplate(slug: form.slug)) : .change(form.change, tag: "")) : nil,
            enabled: form.saves, cancel: FormWords.cancel, submit: { new ? templates.list?.create() : templates.page?.submit() }, cancelled: { configure.back() }
        )
        let lines = form.fields.refused
        let refusal = lines.first.map { FieldProblem($0, remedy: lines.count > 1 ? lines.dropFirst().joined(separator: " ") : nil) }
        let name = templates.page?.page.name
        return FormPage(
            new ? NamedTemplateWords.newTemplate : NamedTemplateWords.change, crumb: configure.crumb, parent: new ? nil : name.map(configure.editing), acts: acts, refusal: refusal
        ) {
            if let theirs = form.theirs { changedSince(theirs) }
            Kit.FormSection {
                Kit.TextField(NamedTemplateWords.name, text: bound(form, \.name), error: form.problems[.name], takesKeys: true, id: TemplateIDs.name)
                if form.isNew {
                    Kit.TextField(
                        NamedTemplateWords.slug, text: bound(form, \.slug), helper: NamedTemplateWords.slugHelp, error: form.problems[.slug], code: true, id: TemplateIDs.slug
                    )
                }
                Kit.TextField(NamedTemplateWords.description, text: bound(form, \.description), error: form.problems[.description], id: TemplateIDs.description)
            }
            repositories(form)
            size(form)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.configureOpened(.templates))
    }

    private func changedSince(_ theirs: SandboxTemplate) -> some View {
        let who = theirs.changed.flatMap { templates.store?.namedTemplates.names[$0.by] }
        let at = theirs.changed.map { TemplateBuild.clock($0.at, templates.timeZone) }
        return Kit.Banner(title: EnvironmentWords.changedSince, sentence: EnvironmentWords.changedBy(who, at: at)) {
            Kit.Button(NamedTemplateWords.startOver, size: .small) {
                templates.page?.startOver()
            }
        }
    }

    private func repositories(_ form: TemplateForm) -> some View {
        Kit.FormSection(NamedTemplateWords.repositories) {
            ForEach(Array(form.fields.repos.enumerated()), id: \.offset) { row, repository in
                // The address over its folder, each the column's width less ×: an address is long.
                HStack(alignment: .top, spacing: Look.Space.s) {
                    VStack(alignment: .leading, spacing: Look.Space.s) {
                        Kit.TextField(
                            NamedTemplateWords.repositoryAddress,
                            text: Binding(get: { repository.url }, set: { typed in edit { $0.fields.typeURL(typed, row: row) } }),
                            placeholder: "github.com/acme/app", error: form.fields.urlsRefused[row], code: true, id: TemplateIDs.url(row)
                        )
                        Kit.TextField(
                            NamedTemplateWords.folder, text: Binding(get: { repository.path }, set: { typed in edit { $0.fields.typePath(typed, row: row) } }),
                            error: form.fields.pathsRefused[row], code: true, id: TemplateIDs.path(row)
                        )
                    }
                    // A field's label kept empty over it, so × stands level with the address's box.
                    Kit.FormField(" ") {
                        Kit.IconButton(.symbol(.close), tip: NamedTemplateWords.removeRepository) { edit { $0.fields.removeRepo(row) } }
                            .accessibilityIdentifier(TemplateIDs.remove(row))
                            .frame(height: FieldSize.regular.height)
                    }
                    .fixedSize()
                }
            }
            Kit.Button(NamedTemplateWords.addRepository, size: .small) { edit { $0.fields.addRepo() } }.accessibilityIdentifier(TemplateIDs.addRepository)
        }
    }

    private func size(_ form: TemplateForm) -> some View {
        Kit.FormSection(NamedTemplateWords.size) {
            Kit.FormField(nil, helper: form.fields.sizeHelp) {
                Kit.Segmented(
                    NamedTemplateWords.size, RepositoriesAndSize.Size.allCases.map { (value: $0, title: $0.rawValue) },
                    chosen: Binding(get: { form.fields.size }, set: { size in edit { $0.fields.choose(size) } })
                )
                .accessibilityIdentifier(TemplateIDs.size)
            }
            if form.fields.size == .custom {
                HStack(alignment: .top, spacing: Look.Space.s) {
                    ForEach([(RepositoriesAndSize.Part.cores, NamedTemplateWords.cores), (.memory, NamedTemplateWords.memory), (.disk, NamedTemplateWords.disk)], id: \.0) { part, label in
                        Kit.TextField(
                            label, text: Binding(get: { form.fields.custom[part] ?? "" }, set: { typed in edit { _ = $0.fields.typeCustom(part, typed) } }),
                            error: form.fields.customRefused[part], id: TemplateIDs.custom(part)
                        )
                    }
                }
            }
        }
    }
}
