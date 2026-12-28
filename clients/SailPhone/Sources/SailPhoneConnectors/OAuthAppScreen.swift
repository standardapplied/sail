import SailAPI
import SailDesign
import SailPanels
import SailPhoneConfigure
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// The server's OAuth app of one provider (``OAuthAppDraft``), an admin's, from a new connector's Set it up: its client ID, its client
/// secret (write-only: one set is said Set, never shown) and the server's address the provider sends people back to; the bar saves
/// from a filled ink check, busy in place; More deletes it (asked first). Read as it shows; the server's words where it could not be.
struct OAuthAppScreen: View {
    let session: PhoneSession
    let provider: Connector.Provider
    @State private var draft: OAuthAppDraft
    @State private var asksDelete = false
    @State private var asksLeave = false
    @State private var watcher = FormWatcher()
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss

    init(session: PhoneSession, provider: Connector.Provider, standing: @escaping @MainActor () -> AgentsStanding) {
        self.session = session
        self.provider = provider
        _draft = State(initialValue: OAuthAppDraft(provider: provider, standing: standing()))
    }

    private var name: String {
        FoundationWords.provider(.known(provider))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let unread = draft.unread {
                    ConfigureLack(title: ConnectorWords.oauthApp, words: unread, retry: { Task { await read() } })
                } else if draft.step == .reading {
                    ConfigureLoader(rows: 3, said: FoundationWords.reading(ConnectorWords.oauthApp))
                } else {
                    form
                }
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: draft.refusal)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(look.ground).ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar { bar }
        .confirmationDialog(ConnectorWords.deleteAppAsk, isPresented: $asksDelete, titleVisibility: .visible) {
            Button(ConnectorWords.deleteApp, role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ConnectorWords.deleteAppSaid)
        }
        .alert(ConnectorWords.leave, isPresented: $asksLeave) {
            Button(ConnectorWords.discard, role: .destructive) { discard() }
            Button(ConnectorWords.keepEditing, role: .cancel) { watcher.leave = nil }
        } message: {
            Text(ConnectorWords.leaveSaid)
        }
        .task { if draft.step == .reading { await read() } }
        .onAppear(perform: guardTyped)
        .onDisappear { shell?.releaseUnsaved(watcher) }
        .accessibilityIdentifier("oauth-app-page")
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            TouchCardGroup(ruleInset: TouchCard.lead) {
                FormField(label: ConnectorWords.clientID, text: $draft.clientID, prompt: ConnectorWords.clientID, mono: true, id: "oauth-app-client-id")
                FormField(
                    label: ConnectorWords.clientSecret, text: $draft.secret, prompt: draft.secretSet ? ConnectorWords.secretSet + ". " + ConnectorWords.secretNew : ConnectorWords.secretPrompt,
                    secret: true, id: "oauth-app-secret"
                )
                FormField(label: ConnectorWords.redirect, text: $draft.redirect, prompt: "https://sail.example.com", mono: true, id: "oauth-app-redirect")
            }
            .onPage()
            .disabled(!draft.allowed)
            if let refusal = draft.refusal { PageNote(words: refusal, error: true).accessibilityIdentifier("oauth-app-refused") }
        }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: leave) { BarSymbol.back.image }
                .tip("Back")
                .accessibilityLabel("Back")
                .accessibilityIdentifier("oauth-app-back")
        }
        BarTitleItem(ConnectorWords.oauthApp, detail: name)
        if draft.deletes || draft.step == .deleting {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(ConnectorWords.deleteApp, systemImage: Symbol.trash.rawValue, role: .destructive) { asksDelete = true }
                        .accessibilityIdentifier("oauth-app-delete")
                } label: {
                    if draft.step == .deleting { ProgressView().controlSize(.small) } else { BarSymbol.more.image }
                }
                .disabled(draft.step != .editing)
                .tip(ConnectorWords.more)
                .accessibilityLabel(ConnectorWords.more)
                .accessibilityIdentifier("oauth-app-more")
            }
        }
        if draft.allowed {
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                SaveDisc(busy: draft.step == .saving, ready: draft.saves, identifier: "oauth-app-save", action: save)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private func read() async {
        if let answer = await session.store.readOAuthApps() { draft.read(answer) }
    }

    private func save() {
        guard let change = draft.save() else { return }
        Task {
            if let answer = await session.store.setOAuthApp(provider, change) { draft.saved(answer) } else { draft.unsent() }
        }
    }

    private func delete() {
        guard draft.delete() else { return }
        Task {
            if let answer = await session.store.deleteOAuthApp(provider) { draft.deleted(answer) } else { draft.unsent() }
        }
    }

    private func guardTyped() {
        watcher.page = .configure(.oauthApp(provider.rawValue))
        watcher.holds = { [draft = $draft] in draft.wrappedValue.holdsUnsaved && draft.wrappedValue.step == .editing }
        watcher.ask = { [asks = $asksLeave, watcher] leave in
            watcher.leave = leave
            asks.wrappedValue = true
        }
        shell?.guardUnsaved(watcher)
    }

    private func leave() {
        if draft.holdsUnsaved { asksLeave = true } else { dismiss() }
    }

    private func discard() {
        shell?.releaseUnsaved(watcher)
        if let leave = watcher.leave {
            watcher.leave = nil
            leave()
        } else {
            dismiss()
        }
    }
}
