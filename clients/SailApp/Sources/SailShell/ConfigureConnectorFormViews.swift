import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// What a new connector's form connects, said over its fields in the catalog's words.
struct ConnectorFormLead: View {
    let words: String
    @Environment(\.look) private var look

    var body: some View {
        Text(words).font(.interface(.body)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
    }
}

/// Whose a new connector is, as a form asks it: one of what the person may choose (Company, A channel, Yours), in words alone where
/// they may choose but one; and for a channel's, which channel, with why the server refused it under it.
struct ConnectorWhoseFields: View {
    let offered: [ConnectorWhose]
    @Binding var whose: ConnectorWhose
    let channels: [Channel]
    var refusal: String?
    @Environment(\.look) private var look

    var body: some View {
        Kit.FormField(ConnectorWords.whose) {
            if offered.count > 1 {
                Kit.Segmented(ConnectorWords.whose, offered.map { (value: $0.kind, title: $0.said) }, chosen: Binding(get: { whose.kind }, set: { if $0 != whose.kind { whose = $0 } }))
                    .accessibilityIdentifier(ConnectorIDs.whose)
            } else {
                Text(whose.said).font(.interface(.label)).foregroundStyle(Color(look.text)).accessibilityIdentifier(ConnectorIDs.whose)
            }
        }
        if case let .channel(id) = whose {
            Kit.FormField(ConnectorWords.channel, error: refusal) {
                Kit.Select(
                    ConnectorWords.channel, channels.map { (value: $0.id, title: "# " + $0.name) }, chosen: Binding<String?>(get: { id }, set: { whose = .channel($0) }),
                    placeholder: ConnectorWords.pickChannel, id: ConnectorIDs.channel
                )
            }
        }
    }
}

/// A connector's form while what it edits is read: its skeleton, the server's words with Try again where its lists could not be
/// read, that it is gone where it was deleted meanwhile; read, the form itself.
struct ConnectorEditView: View {
    let form: ConnectorFormModel
    let pages: ConfigurePages
    let configure: ConfigureModel

    var body: some View {
        if let draft = form.draft, form.reads == .shown {
            ConnectorFormView(form: form, draft: draft, pages: pages, configure: configure)
        } else {
            PageFrame(ConnectorWords.edit, crumb: connectorsCrumb(configure)) {
                switch form.reads {
                case .reading, .shown:
                    Kit.Loader(Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: FoundationWords.reading(FoundationWords.connectors), identifier: ShellIDs.configureLoader(.connectors))
                case let .failed(words, again):
                    PageNotice(title: FoundationWords.unread(FoundationWords.connectors), words: words, failed: true, action: again ? FoundationWords.tryAgain : nil, press: pages.readAgain)
                case .gone:
                    PageNotice(title: ConnectorWords.gone, words: ConnectorWords.goneSaid)
                }
            }
            .openedPageKeys(configure)
            .accessibilityIdentifier(ShellIDs.configureOpened(.connectors))
        }
    }
}

/// The form of an HTTP API or an MCP server's connector, or of a signed-in one's name (``ConnectorDraft``, the phone's), as a page over
/// Connectors: Cancel and its one primary at its head's end (Add connector for a new one, Save for one edited), busy in place. Whose it
/// is (a new one's alone) and its name, its slug under it; then exactly the fields its provider's form names, the key typed concealed,
/// never shown back: one held says Set in its field. A refusal that names a field is said under it, any other over the form; where
/// someone else changed what the person changed too it says who, and saving asks before it replaces theirs.
struct ConnectorFormView: View {
    let form: ConnectorFormModel
    let draft: ConnectorDraft
    let pages: ConfigurePages
    let configure: ConfigureModel

    var body: some View {
        let new = draft.editing == nil, saving = draft.step == .saving
        let acts = FormActs(
            new ? ConnectorWords.addIt : ConnectorWords.save, busy: saving ? (new ? ConnectorWords.adding : ConnectorWords.saving) : nil, enabled: draft.saves,
            cancel: FormWords.cancel, submit: form.submit, cancelled: { configure.backToList() }
        )
        let binding = Binding<ConnectorDraft>(get: { form.draft ?? draft }, set: { form.draft = $0 })
        FormPage(Self.title(draft, preset: form.preset), crumb: connectorsCrumb(configure), acts: acts, refusal: draft.refusal) {
            if let notice = draft.notice {
                Kit.Banner(.warning, title: notice) {}.accessibilityIdentifier(ConnectorIDs.notice)
            }
            if new, let description = form.preset?.description { ConnectorFormLead(words: description) }
            Kit.FormSection {
                if draft.asksWhose {
                    ConnectorWhoseFields(offered: draft.offered, whose: binding.whose, channels: pages.channels, refusal: draft.refusals[.channel])
                }
                Kit.TextField(
                    ConnectorWords.name, text: binding.name, placeholder: ConnectorWords.newConnector, helper: draft.slug.isEmpty ? nil : draft.slug,
                    error: draft.refusals[.name] ?? draft.refusals[.slug], takesKeys: true, id: ConnectorIDs.name
                )
            }
            if draft.fields.count > 1 {
                Kit.FormSection { fields(binding) }
            }
        }
        .accessibilityIdentifier(ShellIDs.configureOpened(.connectors))
    }

    /// What the form is called: a new one by its plugin, an edited one by its connector.
    static func title(_ draft: ConnectorDraft, preset: Plugin?) -> String {
        draft.editing.map { ConnectorWords.editing($0.name) } ?? preset?.name ?? ConnectorWords.newConnector
    }

    @ViewBuilder private func fields(_ binding: Binding<ConnectorDraft>) -> some View {
        if draft.fields.contains(.address) {
            Kit.TextField(ConnectorWords.address, text: binding.address, placeholder: ConnectorWords.addressPrompt, error: draft.refusals[.address], code: true, id: ConnectorIDs.address)
        }
        if draft.fields.contains(.hosts) {
            Kit.TextField(ConnectorWords.hosts, text: binding.hosts, placeholder: ConnectorWords.hostsPrompt, error: draft.refusals[.hosts], code: true, id: ConnectorIDs.hosts)
        }
        if draft.fields.contains(.header) {
            Kit.TextField(ConnectorWords.header, text: binding.header, placeholder: ConnectorWords.headerPrompt, error: draft.refusals[.header], code: true, id: ConnectorIDs.header)
        }
        if draft.fields.contains(.scheme) {
            Kit.TextField(ConnectorWords.scheme, text: binding.scheme, placeholder: ConnectorWords.schemePrompt, error: draft.refusals[.scheme], code: true, id: ConnectorIDs.scheme)
        }
        if draft.fields.contains(.key) {
            Kit.TextField(
                ConnectorWords.key, text: binding.key, placeholder: draft.keyPrompt, helper: ConnectorWords.keptOnServerKey, error: draft.refusals[.key], secure: true,
                id: ConnectorIDs.key
            )
        }
    }
}

/// A provider's OAuth app (``OAuthAppDraft``, the phone's; an admin's alone), as a page over Connectors from a new connector's Set it
/// up: its client ID, its client secret, typed concealed and never shown back (one held says Set in its field), and the server's
/// address the provider sends people back to; Cancel and Save at its head's end, busy in place, a refusal over the form. Under the
/// fields, where an app is held, Delete OAuth app with what it stops, a destructive that is never filled, asked first. Read as it
/// shows; the server's words with Try again where it could not be.
struct OAuthAppPageView: View {
    let app: OAuthAppFormModel
    let configure: ConfigureModel
    @Environment(\.look) private var look

    var body: some View {
        if let draft = app.draft, draft.unread == nil, draft.step != .reading {
            form(draft)
        } else {
            PageFrame(app.draft.map(Self.title) ?? ConnectorWords.oauthApp, crumb: connectorsCrumb(configure)) {
                if let unread = app.draft?.unread {
                    PageNotice(title: FoundationWords.unread(ConnectorWords.oauthApp), words: unread, failed: true, action: FoundationWords.tryAgain, press: app.read)
                } else {
                    Kit.Loader(Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: FoundationWords.reading(ConnectorWords.oauthApp), identifier: ShellIDs.configureLoader(.connectors))
                }
            }
            .openedPageKeys(configure)
            .accessibilityIdentifier(ShellIDs.configureOpened(.connectors))
        }
    }

    static func title(_ draft: OAuthAppDraft) -> String {
        ConnectorWords.oauthApp(of: FoundationWords.provider(.known(draft.provider)))
    }

    private func form(_ draft: OAuthAppDraft) -> some View {
        let deleting = draft.step == .deleting
        let acts = FormActs(
            ConnectorWords.save, busy: draft.step == .saving ? ConnectorWords.saving : nil, enabled: draft.saves, cancel: FormWords.cancel, submit: app.submit,
            cancelled: { configure.backToList() }
        )
        let binding = Binding<OAuthAppDraft>(get: { app.draft ?? draft }, set: { app.draft = $0 })
        return FormPage(Self.title(draft), crumb: connectorsCrumb(configure), acts: acts, refusal: draft.refusal) {
            Kit.FormSection {
                Kit.TextField(ConnectorWords.clientID, text: binding.clientID, placeholder: ConnectorWords.clientID, code: true, takesKeys: true, id: ConnectorIDs.clientID)
                Kit.TextField(ConnectorWords.clientSecret, text: binding.secret, placeholder: draft.secretPrompt, secure: true, id: ConnectorIDs.secret)
                Kit.TextField(
                    ConnectorWords.redirect, text: binding.redirect, placeholder: ConnectorWords.redirectPrompt, error: draft.redirectRefusal, code: true,
                    id: ConnectorIDs.redirect
                )
            }
            .disabled(!draft.allowed || deleting)
            if draft.deletes || deleting {
                Kit.FormSection(note: ConnectorWords.deleteAppSaid) {
                    Kit.Button(deleting ? ConnectorWords.deleting : ConnectorWords.deleteApp, kind: .destructive, size: .small, busy: deleting, action: app.askDelete)
                        .allowsHitTesting(!deleting)
                        .accessibilityIdentifier(ConnectorIDs.deleteApp)
                }
            }
        }
        .accessibilityIdentifier(ShellIDs.configureOpened(.connectors))
    }
}
