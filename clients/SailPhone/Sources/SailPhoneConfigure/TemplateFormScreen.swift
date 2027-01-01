import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTouchChat
import SailTouchLook
import SwiftUI

/// New template, pushed over the list from its plus: the form ``TemplatesListModel`` holds. Made, the page becomes the template's.
struct NewTemplateScreen: View {
    let session: PhoneSession
    let pages: TemplatePages
    let launch: TemplatesLaunch
    @State private var held: TemplatesListHold?
    @Environment(\.look) private var look

    init(session: PhoneSession, pages: TemplatePages, launch: TemplatesLaunch = TemplatesLaunch()) {
        self.session = session
        self.pages = pages
        self.launch = launch
    }

    var body: some View {
        ZStack {
            Color(look.ground).ignoresSafeArea()
            if let held {
                let model = held.model
                TemplateFormPage(
                    hold: held.hold, title: NamedTemplateWords.newTemplate, detail: nil, launch: launch,
                    form: Binding(get: { model.form }, set: { model.form = $0 }), submit: held.create, startOver: {}, ready: model.mayCreate,
                    begin: { model.beginCreating() }
                )
                .onChange(of: pages.standing()) { _, _ in model.heard() }
            }
        }
        .onAppear { if held?.hold.closed != false { held = pages.list(for: session) } }
    }
}

/// A template's change, pushed over its page: the form ``TemplatePageModel`` holds. Taken, it goes back to the page.
struct TemplateChangeScreen: View {
    let session: PhoneSession
    let slug: String
    let pages: TemplatePages
    let launch: TemplatesLaunch
    @State private var held: TemplatePageHold?
    @Environment(\.look) private var look

    init(session: PhoneSession, slug: String, pages: TemplatePages, launch: TemplatesLaunch = TemplatesLaunch()) {
        self.session = session
        self.slug = slug
        self.pages = pages
        self.launch = launch
    }

    var body: some View {
        ZStack {
            Color(look.ground).ignoresSafeArea()
            if let held {
                let model = held.model
                TemplateFormPage(
                    hold: held.hold, title: NamedTemplateWords.change, detail: model.page.name, launch: launch,
                    form: Binding(get: { model.form }, set: { model.form = $0 }), submit: { model.submit() }, startOver: { model.startOver() },
                    ready: model.page.offers.contains(.change), begin: { model.beginChanging() }
                )
                .onChange(of: pages.standing()) { _, _ in model.heard() }
            }
        }
        .onAppear { if held?.hold.closed != false { held = pages.page(slug, for: session) } }
    }
}

/// The form of a template, a page with Back: its words; each repository with its folder; its size, and Custom's three numbers; and the
/// page's primary, busy in place. A refusal is said under the field it names, or over the primary. Leaving with what was typed asks
/// first, whatever takes the page away; Back waits while the write is on its way.
private struct TemplateFormPage: View {
    let hold: TemplateHold
    let title: String
    let detail: String?
    let launch: TemplatesLaunch
    @Binding var form: TemplateForm?
    let submit: () -> Void
    let startOver: () -> Void
    /// The form may be begun: what it needs is read.
    let ready: Bool
    let begin: () -> Void
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    private static let end = "end"

    var body: some View {
        @Bindable var hold = hold
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let form { fields(form) }
                    Color.clear.frame(height: Look.Space.xxl).accessibilityHidden(true).id(Self.end)
                }
                .configureLoader(reading: form == nil, rows: 3, said: NamedTemplateWords.reading)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: form != nil, initial: true) { _, formed in
                if formed, launch.scrolled { Task { reader.scrollTo(Self.end, anchor: .bottom) } }
            }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(title, detail: detail)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { shell?.pop(.configure(hold.formPlace)) } label: { BarSymbol.back.image }
                    .disabled(form?.underWay == true)
                    .tip("Back")
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("template-form-back")
            }
        }
        .alert(FormWords.leave, isPresented: $hold.asksLeave, presenting: hold.model.leaving) { leaving in
            Button(leaving.leave, role: .destructive) { hold.discard() }
            Button(leaving.stay, role: .cancel) { hold.keepEditing() }
        } message: { leaving in
            Text(leaving.said)
        }
        .sheet(isPresented: $hold.picksSize) { sizes }
        .haptic(.refused, trigger: refused) { old, new in !old && new }
        .onAppear {
            hold.appear(in: shell)
            hold.model.heard()
            sync()
        }
        .onChange(of: form == nil) { _, _ in sync() }
        .onChange(of: ready) { _, _ in sync() }
        .accessibilityIdentifier("template-form")
    }

    private func sync() {
        hold.syncForm(ready: ready, begin: begin)
        fill()
    }

    private var refused: Bool {
        guard let form else { return false }
        return !form.problems.isEmpty || !form.fields.refused.isEmpty || !form.fields.urlsRefused.isEmpty || !form.fields.pathsRefused.isEmpty
            || !form.fields.customRefused.isEmpty
    }

    private func text(_ path: WritableKeyPath<TemplateForm, String>) -> Binding<String> {
        Binding(get: { form?[keyPath: path] ?? "" }, set: { form?[keyPath: path] = $0 })
    }

    @ViewBuilder private func fields(_ typed: TemplateForm) -> some View {
        if typed.theirs != nil {
            TouchNotice(NamedTemplateWords.changedSince) {
                NoticeAction(NamedTemplateWords.startOver) { startOver() }
                    .disabled(typed.underWay)
                    .opacity(typed.underWay ? Look.dim : 1)
                    .accessibilityIdentifier("template-form-start-over")
            }
            .onPage()
        }
        TouchCardGroup(ruleInset: TouchCard.lead) {
            FormField(
                label: NamedTemplateWords.name, text: text(\.name), prompt: NamedTemplateWords.namePrompt, typing: .name, refusal: typed.problems[.name],
                id: "template-form-name"
            )
            if typed.isNew {
                FormField(
                    label: NamedTemplateWords.slug, text: text(\.slug), prompt: NamedTemplateWords.slugPrompt, mono: true, refusal: typed.problems[.slug], id: "template-form-slug",
                    help: NamedTemplateWords.slugHelp
                )
            }
            FormField(
                label: NamedTemplateWords.description, text: text(\.description), prompt: "", typing: .prose, refusal: typed.problems[.description],
                id: "template-form-description"
            )
        }
        .onPage()
        .disabled(typed.underWay)
        repositories(typed).disabled(typed.underWay)
        size(typed).disabled(typed.underWay)
        ForEach(typed.fields.refused, id: \.self) { words in PageNote(words: words, error: true).accessibilityIdentifier("template-form-refused") }
        PagePrimary(
            words: typed.isNew ? NamedTemplateWords.create : NamedTemplateWords.saveChanges, busy: typed.underWay,
            busyWords: NamedTemplateWords.underWay(typed.isNew ? .create(NewTemplate(slug: "")) : .change(TemplateChange(), tag: "")), enabled: typed.saves,
            id: "template-form-submit", action: submit
        )
        .onPage(top: Look.Space.xl)
    }

    @ViewBuilder private func repositories(_ typed: TemplateForm) -> some View {
        TouchCardHead(NamedTemplateWords.repositories).padding(.horizontal, TouchCard.side)
        ForEach(Array(typed.fields.repos.indices), id: \.self) { row in
            TouchCardGroup(ruleInset: TouchCard.lead) {
                FormField(
                    label: NamedTemplateWords.repositoryAddress,
                    text: Binding(get: { form?.fields.repos[safe: row]?.url ?? "" }, set: { form?.fields.typeURL($0, row: row) }),
                    prompt: NamedTemplateWords.repositoryPrompt, mono: true, refusal: typed.fields.urlsRefused[row], id: "template-form-url-\(row)"
                )
                FormField(
                    label: NamedTemplateWords.folder,
                    text: Binding(get: { form?.fields.repos[safe: row]?.path ?? "" }, set: { form?.fields.typePath($0, row: row) }),
                    prompt: NamedTemplateWords.folderPrompt, mono: true, refusal: typed.fields.pathsRefused[row], id: "template-form-folder-\(row)"
                )
            }
            .onPage(top: row == 0 ? 0 : Look.Space.s)
            if typed.fields.repos.count > 1 {
                let repository = typed.fields.repos[row].url
                RowButton(NamedTemplateWords.removeRepository) { form?.fields.removeRepo(row) }
                    .accessibilityLabel(NamedTemplateWords.removes(repository.isEmpty ? "\(row + 1)" : repository))
                    .disabled(typed.underWay)
                    .padding(.horizontal, TouchCard.side + TouchCard.lead)
                    .padding(.top, Look.Space.s)
                    .accessibilityIdentifier("template-form-remove-\(row)")
            }
        }
        RowButton(NamedTemplateWords.addRepository) { form?.fields.addRepo() }
            .padding(.horizontal, TouchCard.side + TouchCard.lead)
            .padding(.top, Look.Space.s)
            .accessibilityIdentifier("template-form-add")
    }

    @ViewBuilder private func size(_ typed: TemplateForm) -> some View {
        TouchCardGroup(ruleInset: TouchCard.lead) {
            Button { hold.picksSize = true } label: { TouchCardRow(NamedTemplateWords.size, value: typed.fields.size.rawValue, opens: true) }
                .buttonStyle(.row(.card))
                .accessibilityIdentifier("template-form-size")
            if typed.fields.size == .custom {
                custom(.cores, NamedTemplateWords.cores, typed)
                custom(.memory, NamedTemplateWords.memory, typed)
                custom(.disk, NamedTemplateWords.disk, typed)
            }
        }
        .onPage(top: Look.Space.xl)
        PageNote(words: typed.fields.sizeHelp)
    }

    private func custom(_ part: RepositoriesAndSize.Part, _ label: String, _ typed: TemplateForm) -> some View {
        FormField(
            label: label, text: Binding(get: { form?.fields.custom[part] ?? "" }, set: { form?.fields.typeCustom(part, $0) }), prompt: "",
            typing: .name, refusal: typed.fields.customRefused[part], id: "template-form-\(part)"
        )
        .keyboardType(.numberPad)
    }

    private var sizes: some View {
        ChoiceSheet(
            title: NamedTemplateWords.size,
            options: RepositoriesAndSize.Size.allCases.map { size in
                ChoiceOption(choice: size, title: size.rawValue, detail: size.preset.map { FoundationWords.size(cpu: $0.cores, memory: "\($0.memory)GB") })
            },
            chosen: form?.fields.size, id: "template-form-sizes"
        ) { form?.fields.choose($0) }
    }

    /// What the launch types into the form, for a frame of each state.
    private func fill() {
        guard launch.fills, !hold.launched, var typed = form else { return }
        hold.launched = true
        if typed.isNew { (typed.slug, typed.name, typed.description) = ("web-app", "Web app", "Node, pnpm and a browser for the front end.") }
        if !typed.isNew { typed.name += " (Java 25)" }
        typed.fields.typeURL("github.com/acme/web", row: 0)
        for row in 1 ..< max(launch.repositories, 1) {
            typed.fields.addRepo()
            typed.fields.typeURL("github.com/acme/design-system", row: row)
        }
        if launch.custom { typed.fields.choose(.custom) }
        form = typed
        if launch.submits { submit() }
        if launch.leaves { shell?.pop(.configure(hold.formPlace)) }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
