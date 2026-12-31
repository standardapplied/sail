import AppKit
import SailAPI
import SailControls
import SailLook
import SailPanels
import SwiftUI

/// New workspace on a sheet over the window: the kit's form (``NewWorkspaceModel``) drawn by ``NewWorkspaceView``. Cancel and Escape
/// put it away, asking first where it holds something to lose, in the words every form asks in, on a sheet over its own; while its
/// create is under way neither does anything. Created, the sheet goes and says which thread, where and by what title; its store gone,
/// it is withdrawn with nothing asked.
@MainActor
package final class NewWorkspaceSheet {
    package let form: NewWorkspaceModel
    package let panel: HostedSheet
    /// The question leaving it asks, while it does.
    package private(set) var question: Sheet?
    /// The workspace created: its thread, its channel and its title.
    var onMade: @MainActor (_ thread: String, _ channel: String, _ title: String) -> Void = { _, _, _ in }
    /// Told when it ends, made, left or withdrawn.
    var onEnd: @MainActor () -> Void = {}
    private let titleFont: TitleFont
    private let mono: LabelFont
    private var ended = false

    var look: Look {
        didSet {
            guard look != oldValue else { return }
            panel.host.rootView = root()
            question?.look = look
        }
    }

    init(form: NewWorkspaceModel, look: Look, titleFont: TitleFont, mono: LabelFont) {
        self.form = form
        self.look = look
        self.titleFont = titleFont
        self.mono = mono
        panel = HostedSheet(root: AnyView(EmptyView()), title: NewWorkspaceWords.newWorkspace)
        panel.host.rootView = root()
        panel.cancels = { [weak self] in self?.leave() }
        form.onCreated = { [weak self] thread in self?.made(thread) }
    }

    func ask(on window: NSWindow) {
        form.start()
        window.beginSheet(panel)
    }

    /// Cancel pressed, or Escape: put away, once the person says so where that would lose something.
    package func leave() {
        guard !form.busy, question == nil else { return }
        guard let leaving = form.leaving else { return withdraw() }
        let asked = Sheet(title: leaving.title, body: leaving.said, confirm: leaving.leave, cancel: leaving.stay, kind: .destructive, look: look, titleFont: titleFont)
        question = asked
        asked.ask(on: panel) { [weak self] leaves in
            self?.question = nil
            if leaves { self?.withdraw() }
        }
    }

    /// Put away with nothing asked; nothing once it ended.
    func withdraw() {
        guard !ended else { return }
        ended = true
        form.stop()
        question?.withdraw()
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
        onEnd()
    }

    private func made(_ thread: String) {
        guard let channel = form.channel else { return withdraw() }
        let title = form.title.trimmingCharacters(in: .whitespacesAndNewlines)
        withdraw()
        onMade(thread, channel, title)
    }

    private func root() -> AnyView {
        AnyView(
            NewWorkspaceView(form: form) { [weak self] in self?.leave() }
                .environment(\.look, look).environment(\.mono, MonoFaces(mono)).environment(\.serif, SerifFaces(titleFont))
        )
    }
}

/// What the drive and VoiceOver find New workspace's fields by; its buttons and its refusal are any form's (``FormIDs``).
package enum NewWorkspaceIDs {
    package static let sheet = "workspace.new", title = "workspace.new.title", channel = "workspace.new.channel", template = "workspace.new.template", host = "workspace.new.host"
}

/// New workspace's form as its sheet draws it: its head in the sheet's serif and the one line of what a workspace is; the title, which
/// holds the keys, the channel, and, where there is anything to choose, the template and the machine, each saying more of what is
/// chosen under it where the kit does, or why its choices could not be read with Try again; a refusal under the field it names, else
/// over the buttons in a banner, as every form's; and the footer under a hairline, Cancel and Create workspace, busy in place while it
/// is on its way, every field then off. Return creates.
package struct NewWorkspaceView: View {
    @Bindable var form: NewWorkspaceModel
    let cancel: @MainActor () -> Void
    @Environment(\.look) private var look
    @Environment(\.serif) private var serif

    package init(form: NewWorkspaceModel, cancel: @escaping @MainActor () -> Void) {
        self.form = form
        self.cancel = cancel
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: SheetMeasure.gap) {
                VStack(alignment: .leading, spacing: Look.Space.xs) {
                    Text(NewWorkspaceWords.newWorkspace).font(serif.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
                    Text(NewWorkspaceWords.said).font(.interface(.label)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: FormMeasure.between) { fields }.disabled(form.busy).onSubmit { form.create() }
                if let refusal = form.refusal {
                    Kit.Banner(.error, title: refusal.said, sentence: refusal.remedy) {}.accessibilityIdentifier(FormIDs.refusal)
                }
            }
            .padding(SheetMeasure.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            Hairline(.across)
            HStack(spacing: SheetMeasure.buttonGap) {
                Spacer(minLength: 0)
                Kit.Button(FormWords.cancel, role: .cancel) { cancel() }.disabled(form.busy).accessibilityIdentifier(FormIDs.cancel)
                Kit.Button(form.busy ? NewWorkspaceWords.creating : NewWorkspaceWords.create, kind: .primary, busy: form.busy, role: .primaryAction) { form.create() }
                    .disabled(!form.creates && !form.busy)
                    .allowsHitTesting(!form.busy)
                    .accessibilityIdentifier(FormIDs.primary)
            }
            .padding(SheetMeasure.footer)
        }
        .frame(width: Sheet.width)
        .background(Color(look.surfacePop))
        .accessibilityIdentifier(NewWorkspaceIDs.sheet)
    }

    @ViewBuilder private var fields: some View {
        Kit.TextField(
            NewWorkspaceWords.title, text: $form.title, placeholder: NewWorkspaceWords.titlePrompt, error: form.refusals[.title], takesKeys: true, id: NewWorkspaceIDs.title
        )
        Kit.FormField(NewWorkspaceWords.channel, error: form.refusals[.channel]) {
            Kit.Select(
                NewWorkspaceWords.channel, form.channels.map { (value: $0.id, title: FoundationWords.channel($0.name)) }, chosen: $form.channel,
                placeholder: ConnectorWords.pickChannel, id: NewWorkspaceIDs.channel
            )
        }
        if !form.templates.isEmpty {
            choice(NewWorkspaceWords.template, of: form.templates, form.template, error: form.refusals[.template], templates)
        } else if let unread = form.unread[.template] {
            failed(NewWorkspaceWords.template, unread, of: .template, id: NewWorkspaceIDs.template)
        }
        if !form.hosts.isEmpty {
            choice(NewWorkspaceWords.host, of: form.hosts, form.host, error: form.refusals[.host], hosts)
        } else if let unread = form.unread[.host] {
            failed(NewWorkspaceWords.host, unread, of: .host, id: NewWorkspaceIDs.host)
        }
    }

    private var templates: Kit.Select<String?> {
        select(NewWorkspaceWords.template, form.templates, chosen: $form.template, id: NewWorkspaceIDs.template)
    }

    /// The machines, each that is not online saying so after its name.
    var hosts: Kit.Select<String?> {
        select(NewWorkspaceWords.host, form.hosts, chosen: $form.host, id: NewWorkspaceIDs.host) { host in form.hosts.first { $0.id == host }?.detail }
    }

    /// The kit's choices, the first of them the one that names none, `detail` what the menu says after each.
    private func select(
        _ name: String, _ choices: [NewWorkspaceModel.Choice], chosen: Binding<String?>, id: String, detail: @escaping (String?) -> String? = { _ in nil }
    ) -> Kit.Select<String?> {
        Kit.Select(
            name, choices.map { (value: $0.id, title: $0.title) }, chosen: Binding<String??>(get: { chosen.wrappedValue }, set: { if let picked = $0 { chosen.wrappedValue = picked } }),
            id: id, detail: detail
        )
    }

    /// `select`'s field, with more of the one `chosen` among `choices` under it.
    private func choice(_ name: String, of choices: [NewWorkspaceModel.Choice], _ chosen: String?, error: FieldProblem?, _ select: Kit.Select<String?>) -> some View {
        Kit.FormField(name, helper: choices.first { $0.id == chosen }?.detail, error: error) { select }
    }

    /// Field `name` whose choices could not be read: why, in their place, with Try again where that may help.
    private func failed(_ name: String, _ unread: NewWorkspaceModel.Unread, of field: NewWorkspaceModel.Field, id: String) -> some View {
        Kit.FormField(name) {
            PageNote(words: unread.words, again: unread.again ? { form.tryAgain(field) } : nil).accessibilityIdentifier(id)
        }
    }
}
