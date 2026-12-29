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
    @State private var watcher = EditWatcher()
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
                Group {
                    if let unread = draft.unread {
                        ConfigureLack(title: ConnectorWords.oauthApp, words: unread, retry: { Task { await read() } })
                    } else {
                        form
                    }
                }
                .configureLoader(reading: draft.unread == nil && draft.step == .reading, rows: 3, said: FoundationWords.reading(ConnectorWords.oauthApp))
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
        .alert(FormWords.leave, isPresented: $asksLeave) {
            Button(FormWords.discard, role: .destructive) { discard() }
            Button(FormWords.keepEditing, role: .cancel) { watcher.stay() }
        } message: {
            Text(FormWords.leaveSaid)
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
                    BarSymbol.more.image.busy(draft.step == .deleting, side: TouchBusyMark.bar)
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
            guard let answer = await session.store.setOAuthApp(provider, change) else { return draft.unsent() }
            draft.saved(answer)
            Haptic.play(Self.feel(answer))
        }
    }

    private func delete() {
        guard draft.delete() else { return }
        Task {
            guard let answer = await session.store.deleteOAuthApp(provider) else { return draft.unsent() }
            draft.deleted(answer)
            Haptic.play(Self.feel(answer))
        }
    }

    /// How an answered write is felt: done where the server took it, refused as its words appear.
    private static func feel(_ answer: Result<some Sendable, SailError>) -> Haptic {
        switch answer {
        case .success: .done
        case .failure: .refused
        }
    }

    private func guardTyped() {
        watcher.page = .configure(.oauthApp(provider.rawValue))
        watcher.holds = { [draft = $draft] in draft.wrappedValue.holdsUnsaved && draft.wrappedValue.step == .editing }
        watcher.ask = { [asks = $asksLeave] in
            asks.wrappedValue = true
            return true
        }
        shell?.guardUnsaved(watcher)
    }

    private func leave() {
        if draft.holdsUnsaved { asksLeave = true } else { dismiss() }
    }

    private func discard() {
        shell?.releaseUnsaved(watcher)
        if !watcher.goOn() { dismiss() }
    }
}
