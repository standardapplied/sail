import SailAPI
import SailDesign
import SailPanels
import SailPhoneConfigure
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// One machine's page (``RunnerPageModel``), pushed from its row on Compute: what it is in the bar; a card of what it says (its status,
/// its sandboxes, its system, when last heard from); and, where the person may, Revoke, asked first, saying that sandboxes running on
/// it are cut off. Revoked, the page goes back and a toast says so. The server itself and another person's Mac offer no Revoke.
struct RunnerScreen: View {
    let session: PhoneSession
    let id: String
    let standing: @MainActor () -> AgentsStanding
    let launch: ConnectorsLaunch
    @State private var holds: ConfigureHolds
    @State private var asksRevoke = false
    @State private var refusal: String?
    @State private var launched = false
    @Environment(\.look) private var look
    @Environment(\.toasts) private var toasts
    @Environment(\.dismiss) private var dismiss

    init(session: PhoneSession, id: String, standing: @escaping @MainActor () -> AgentsStanding, launch: ConnectorsLaunch) {
        self.session = session
        self.id = id
        self.standing = standing
        self.launch = launch
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: [.runners]))
    }

    var body: some View {
        Watching(session, [.runners, .me]) { store in
            content(RunnerPageModel(id, read: store.foundations.runners, standing: standing(), me: store.me?.person.id, revoking: store.writing(runner: id), refusal: refusal, now: Date()))
        }
        .background(Color(look.ground).ignoresSafeArea())
        .onAppear { holds.appear() }
        .onDisappear { holds.disappear() }
        .accessibilityIdentifier("runner-page")
    }

    @ViewBuilder private func content(_ page: RunnerPageModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    switch page.state {
                    case .reading: EmptyView()
                    case let .failed(words, again):
                        ConfigureLack(title: FoundationWords.unread(FoundationWords.machines), words: words, retry: again ? { session.store.readFoundationsAgain() } : nil)
                    case .gone:
                        ConfigureLack(title: ConnectorWords.machineGone, words: ConnectorWords.machineGoneSaid)
                        if let refusal { PageNote(words: refusal, error: true).accessibilityIdentifier("runner-revoke-refused") }
                    case .shown: shown(page)
                    }
                }
                .configureLoader(reading: page.state == .reading, rows: 3, said: FoundationWords.reading(FoundationWords.machines))
            }
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .barTitle(page.title.isEmpty ? ConfigurePlace.runner(id).title : page.title, detail: page.kind.isEmpty ? nil : page.kind)
        .confirmationDialog(page.revokeAsk, isPresented: $asksRevoke, titleVisibility: .visible) {
            Button(ConnectorWords.revoke, role: .destructive) { revoke(page) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ConnectorWords.revokeSaid)
        }
        .onChange(of: page.revocable) { _, revocable in if !revocable { asksRevoke = false } }
        .onChange(of: page.revocable, initial: true) { _, revocable in
            guard revocable, launch.asksRevoke, !launched else { return }
            launched = true
            asksRevoke = true
        }
    }

    @ViewBuilder private func shown(_ page: RunnerPageModel) -> some View {
        TouchCardGroup(ruleInset: TouchCard.lead) {
            ForEach(page.facts) { fact in
                TouchCardRow(fact.title, value: fact.value).accessibilityElement(children: .combine)
            }
        }
        .onPage()
        if page.revocable {
            TouchCardGroup(ruleInset: TouchCard.lead) {
                Button { asksRevoke = true } label: {
                    TouchCardRow(page.revoking ? ConnectorWords.revoking : ConnectorWords.revoke, tone: .destructive)
                        .overlay(alignment: .trailing) { if page.revoking { TouchBusyMark().padding(.trailing, TouchCard.trail) } }
                }
                .buttonStyle(.row(.card))
                .disabled(page.revoking)
                .accessibilityIdentifier("runner-revoke")
            }
            .onPage(top: Look.Space.xl)
            if let refusal = page.refusal { PageNote(words: refusal, error: true).accessibilityIdentifier("runner-revoke-refused") }
            PageNote(words: ConnectorWords.revokeSaid)
        }
    }

    private func revoke(_ page: RunnerPageModel) {
        refusal = nil
        let name = page.title
        Task {
            switch await session.store.revokeRunner(id) {
            case .success?:
                Haptic.play(.done)
                toasts?.show("Revoked \(name)")
                dismiss()
            case let .failure(error)?:
                refusal = ConnectorWords.refusal(error)
                Haptic.play(.refused)
            case nil: break
            }
        }
    }
}
