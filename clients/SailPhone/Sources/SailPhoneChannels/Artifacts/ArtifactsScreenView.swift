import SailAPI
import SailDesign
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A thread's artifacts, pushed over it from its More menu: what its agents and people published, newest change first, a page at a
/// time as the person reaches the end. With no thread, every artifact the person may see across the company, pushed over Home from
/// its Artifacts section, the same list of the same rows. A row opens its preview, pushed; held, it offers Copy link where it was exported and Delete to
/// its owner, asked of the server, whose refusal is said in its words. Skeleton rows while the first page is read; the server's
/// words and Try again where it failed; a line when there are none.
public struct ArtifactsScreenView: View {
    let session: PhoneSession
    let thread: String?
    @State private var deleting: ArtifactRow?
    /// The page's hold of the thread's list, taken while it shows (``PairedHold``).
    @State private var hold: PairedHold<String>?
    /// The loader of the first read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    public init(session: PhoneSession, thread: String?) {
        self.session = session
        self.thread = thread
    }

    /// The list the store holds it under.
    private var key: String {
        thread ?? SessionStore.everyArtifact
    }

    public var body: some View {
        Watching(session, [.artifacts, .connection]) { store in
            let screen = store.artifactsScreen(thread: key)
            let deletes = WritesStanding(busy: screen.rows?.count { $0.deleting } ?? 0, refused: screen.refused == nil ? 0 : 1)
            content(screen)
                .haptic(.done, trigger: deletes, when: WritesStanding.took)
                .haptic(.refused, trigger: deletes, when: WritesStanding.refused)
        }
        .background(Color(look.ground))
        .barTitle(ArtifactWords.title)
        .onAppear { listHold().appear() }
        .onDisappear { hold?.disappear() }
        .confirmationDialog(ArtifactWords.deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { row in
            Button(ArtifactWords.delete, role: .destructive) { session.store.delete(artifact: row.id) }
        } message: { _ in
            Text(ArtifactWords.deleteWords)
        }
        .accessibilityIdentifier("artifacts-screen")
    }

    private func listHold() -> PairedHold<String> {
        if let hold { return hold }
        let store = session.store
        let made = PairedHold<String>(take: { store.list(artifactsOf: $0) }, give: { store.unlist(artifactsOf: $0) })
        made.want(key)
        hold = made
        return made
    }

    @ViewBuilder
    private func content(_ screen: ArtifactsScreen) -> some View {
        switch (screen.rows, screen.failed) {
        case (nil, let error?):
            ArtifactLack(title: ArtifactWords.cannotList, words: error.description, again: error.mayTryAgain ? { session.store.retry(.artifacts(key)) } : nil)
                .transition(TouchLoader.arrival(arrived))
        case (nil, nil):
            TouchLoader(Array(repeating: .page(glyph: true), count: 5), waitsOn: "Waiting for the server", said: "Loading artifacts") { arrived = true }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.s)
                .frame(maxHeight: .infinity, alignment: .top)
        case let (rows?, _) where rows.isEmpty && !screen.more:
            ArtifactLack(title: ArtifactWords.none, words: ArtifactWords.noneWords, again: nil)
                .transition(TouchLoader.arrival(arrived))
        case let (rows?, failed):
            list(rows, more: screen.more, next: screen.next, failed: failed)
                .refusal(screen.refused) { id in session.store.letGoDelete(of: id) }
                .transition(TouchLoader.arrival(arrived))
        }
    }

    private func list(_ rows: [ArtifactRow], more: Bool, next: String?, failed: SailError?) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    Button { shell?.push(.artifact(row.id)) } label: { ArtifactListRow(row: row).equatable() }
                        .buttonStyle(.row)
                        .disabled(row.deleting)
                        .contextMenu { menu(row) }
                }
                if failed != nil {
                    Button { session.store.retry(.artifacts(key)) } label: {
                        HStack {
                            Text(ArtifactWords.readFailed).sailText(.small).foregroundStyle(Color(look.error))
                            Text(Said.tryAgain).sailText(.small.weighted(.semibold)).foregroundStyle(Color(look.text))
                        }
                        .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.row)
                } else if more {
                    TouchSkeletonRows([.page(glyph: true), .page(glyph: true)])
                        .padding(.horizontal, Look.Space.xl)
                        .task(id: next) { session.store.moreArtifacts(of: key) }
                }
            }
            .padding(.vertical, Look.Space.s)
        }
        .refreshable { await readAgain() }
    }

    /// Pulled: the page of artifacts that failed is asked again, and the pull waits for its answer. The stream keeps the artifacts
    /// held true, so with nothing failed there is nothing to read.
    private func readAgain() async {
        let store = session.store, key = key
        let before = store.artifactsScreen(thread: key)
        await PulledRead.wait(on: session, for: [.artifacts, .connection], ask: { store.retry(.artifacts(key)) }, answered: {
            let now = store.artifactsScreen(thread: key)
            return PulledRead.pageAnswered(failedBefore: before.failed != nil, nextBefore: before.next, failed: now.failed != nil, next: now.next)
        })
    }

    @ViewBuilder
    private func menu(_ row: ArtifactRow) -> some View {
        Button(ArtifactWords.open, systemImage: ArtifactGlyph.symbol(row.kind).rawValue) { shell?.push(.artifact(row.id)) }
        if let link = row.link {
            Button(ArtifactWords.copyLink, systemImage: Symbol.link.rawValue) { UIPasteboard.general.url = link }
        }
        if row.deletes {
            Button(ArtifactWords.delete, systemImage: Symbol.trash.rawValue, role: .destructive) { deleting = row }
        }
    }
}

/// A row of a thread's artifacts: its glyph, title and line, a channel page's row's insets and height, no hairline. Dimmed while its
/// delete is on its way. Equatable: a list of them draws again only the rows that changed.
struct ArtifactListRow: View, Equatable {
    let row: ArtifactRow

    var body: some View {
        ArtifactRowContent(row)
            .padding(.horizontal, Look.Space.xl)
            .padding(.vertical, Look.Space.s)
            .frame(minHeight: Look.Size.bar)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(row.deleting ? Look.dim : 1)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("artifact-row")
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row
    }
}

/// A page with nothing to show but what is said of it: a title, the server's words or a line of its own, and Try again where asking
/// again may mend it.
struct ArtifactLack: View {
    let title: String
    let words: String?
    let again: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            Text(title).sailTitle(.heading).foregroundStyle(Color(look.text)).multilineTextAlignment(.center)
            if let words {
                Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
            }
            if let again {
                Button(Said.tryAgain, action: again)
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                    .fixedSize()
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artifact-lack")
    }
}

extension View {
    /// The server's refusal of a delete, said in an alert in its own words until the person has read it.
    func refusal(_ refused: ArtifactRefusal?, letGo: @escaping (String) -> Void) -> some View {
        alert(
            ArtifactWords.cannotDelete, isPresented: Binding(get: { refused != nil }, set: { if !$0, let refused { letGo(refused.artifact) } }),
            presenting: refused
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { refused in
            Text(refused.error.description)
        }
    }
}
