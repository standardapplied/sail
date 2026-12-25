import SailAPI
import SailDesign
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// What an artifact's page shows, decided from what the store holds of it alone.
enum ArtifactPage: Equatable {
    /// The artifact is not held yet and its read is on its way.
    case reading
    /// The server has no artifact by this id for the person.
    case gone
    /// Its read, or its bytes, failed in the server's words; whether asking again may mend it.
    case failed(String, again: Bool)
    /// Too large to fetch unasked: its summary, and Download.
    case large
    /// Its bytes arriving: the part come, of the whole.
    case arriving(Double)
    /// Its bytes written and checked, shown as their sniff says (``ArtifactViewer``).
    case shown(URL, ArtifactViewer)

    init(_ preview: ArtifactPreview, asked: Bool) {
        if preview.gone {
            self = .gone
            return
        }
        guard let artifact = preview.artifact else {
            self = preview.failed.map { .failed($0.description, again: $0.mayTryAgain) } ?? .reading
            return
        }
        switch preview.bytes {
        case let .written(file, viewer)?: self = .shown(file, viewer)
        case let .failed(error)?: self = .failed(error.description, again: error.mayTryAgain)
        case let .arriving(received, told)?:
            let whole = told ?? artifact.sizeBytes
            self = .arriving(whole > 0 ? Double(received) / Double(whole) : 0)
        case nil: self = artifact.sizeBytes > SessionStore.artifactFetchLimit && !asked ? .large : .arriving(0)
        }
    }

    /// Whether the page holds the bytes now: once the artifact is held, unless it waits for Download. A page whose bytes were refused
    /// as gone keeps its hold, so that refusal stays to say and nothing is asked again by itself.
    var fetches: Bool {
        switch self {
        case .reading, .large: false
        case .gone, .failed, .arriving, .shown: true
        }
    }
}

/// One artifact, pushed full screen over the list or the conversation it was opened from, titled with its title: its bytes fetched as
/// it opens (a large one when the person asks) with a thin line under the bar saying how far they have come, then shown as Quick Look,
/// the text view or a page with no script, as the bytes sniff (``ArtifactViewer``). Share in the bar once the bytes are here; More holds Copy link where it
/// was exported and Delete for its owner. Gone, failed and too large are said in place, the server's words where it gave them.
public struct ArtifactPreviewView: View {
    let session: PhoneSession
    let artifact: String
    /// The person asked for the bytes of one too large to fetch unasked.
    @State private var asked = false
    /// The page's holds of the artifact and of its bytes, taken while it shows and given back as it goes.
    @State private var holds: ArtifactPreviewHolds?
    @State private var deleting = false
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    public init(session: PhoneSession, artifact: String) {
        self.session = session
        self.artifact = artifact
    }

    public var body: some View {
        let _ = session.watch([.artifacts, .downloads, .connection])
        let preview = session.store.artifactPreview(artifact)
        let page = ArtifactPage(preview, asked: asked)
        content(page, preview)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                if case let .arriving(part) = page { ArrivingBar(part: part) }
            }
            .background(Color(look.surface))
            .barTitle(preview.artifact?.title ?? " ")
            .toolbar { bar(preview, page) }
            .onAppear { holds(for: session.store).appear() }
            .onDisappear { holds?.disappear() }
            .onChange(of: page.fetches ? ArtifactPreviewHolds.Bytes(artifact: preview.artifact, asked: asked) : nil, initial: true) { _, bytes in
                holds(for: session.store).want(bytes)
            }
            .onChange(of: session.store.artifactDeleted(artifact)) { _, deleted in if deleted { dismiss() } }
            .refusal(preview.refused) { id in session.store.letGoDelete(of: id) }
            .confirmationDialog(ArtifactWords.deleteTitle, isPresented: $deleting, titleVisibility: .visible) {
                Button(ArtifactWords.delete, role: .destructive) { session.store.delete(artifact: artifact) }
            } message: {
                Text(ArtifactWords.deleteWords)
            }
            .accessibilityIdentifier("artifact-preview")
    }

    /// The page's holds, made once.
    private func holds(for store: SessionStore) -> ArtifactPreviewHolds {
        if let holds { return holds }
        let made = ArtifactPreviewHolds(artifact: artifact, store: store)
        holds = made
        return made
    }

    @ViewBuilder
    private func content(_ page: ArtifactPage, _ preview: ArtifactPreview) -> some View {
        switch page {
        case .reading:
            TouchLoader([.page(glyph: true)], waitsOn: "Waiting for the server", said: "Loading the artifact")
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.l)
                .frame(maxHeight: .infinity, alignment: .top)
        case .gone:
            ArtifactLack(title: ArtifactWords.gone, words: ArtifactWords.goneWords, again: nil)
        case let .failed(words, again):
            ArtifactLack(title: ArtifactWords.cannotOpen, words: words, again: again ? { tryAgain(preview) } : nil)
        case .large:
            summary(preview) {
                Text(ArtifactWords.tooLarge).sailText(.small).foregroundStyle(Color(look.textSecondary))
                Button(ArtifactWords.download) { asked = true }
                    .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                    .fixedSize()
                    .accessibilityIdentifier("artifact-download")
            }
        case .arriving:
            summary(preview) { EmptyView() }
        case let .shown(file, viewer):
            switch viewer {
            case .quickLook: QuickLookView(file: file).ignoresSafeArea(edges: .bottom)
            case .text: TextFileView(file: file)
            case .page: SafePage(file: file).ignoresSafeArea(edges: .bottom)
            case .shareOnly:
                summary(preview) {
                    Text(ArtifactWords.noPreview).sailText(.small).foregroundStyle(Color(look.textSecondary))
                    ShareLink(item: file) { Text(ArtifactWords.share) }
                        .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                        .fixedSize()
                }
            }
        }
    }

    /// The artifact said where its bytes are not shown: its kind's glyph, its title and its line, centred, and what may follow.
    private func summary(_ preview: ArtifactPreview, @ViewBuilder then: () -> some View) -> some View {
        VStack(spacing: Look.Space.m) {
            if let row = preview.row {
                Image(systemName: ArtifactGlyph.symbol(row.kind).rawValue)
                    .sailSymbol(ArtifactPreviewMeasure.glyph)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
                VStack(spacing: Look.Space.xs) {
                    Text(row.title).sailText(.labelStrong).foregroundStyle(Color(look.text)).multilineTextAlignment(.center)
                    Text(row.detail).sailText(.small).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
                }
                .accessibilityElement(children: .combine)
            }
            then()
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tryAgain(_ preview: ArtifactPreview) {
        if let held = preview.artifact { session.store.fetchAgain(bytesOf: held, asked: asked) } else { session.store.retry(.artifact(artifact)) }
    }

    @ToolbarContentBuilder
    private func bar(_ preview: ArtifactPreview, _ page: ArtifactPage) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if case let .shown(file, _) = page {
                ShareLink(item: file) { BarSymbol.share.image }
                    .tip(ArtifactWords.share)
                    .accessibilityIdentifier("artifact-share")
            }
            if let row = preview.row, page != .gone, row.link != nil || row.deletes {
                Menu {
                    if let link = row.link {
                        Button(ArtifactWords.copyLink, systemImage: Symbol.link.rawValue) { UIPasteboard.general.url = link }
                    }
                    if row.deletes {
                        Button(ArtifactWords.delete, systemImage: Symbol.trash.rawValue, role: .destructive) { deleting = true }
                            .disabled(row.deleting)
                    }
                } label: { BarSymbol.more.image }
                    .tip(ThreadWords.more)
                    .accessibilityIdentifier("artifact-more")
            }
        }
    }
}

extension View {
    /// While the conversation `screen` refers to an artifact, its thread's artifacts are listed, so its cards say each one's kind and
    /// size: one read of a page, not one an artifact; let go as the screen goes.
    func artifactsReferred(by screen: ThreadScreen?, in thread: String, store: SessionStore) -> some View {
        modifier(ReferredArtifacts(refers: screen?.lines.contains { $0.refs.contains { $0.opens.isArtifact } } == true, thread: thread, store: store))
    }
}

private struct ReferredArtifacts: ViewModifier {
    let refers: Bool
    let thread: String
    let store: SessionStore
    @State private var hold: PairedHold<String>?

    func body(content: Content) -> some View {
        content
            .onAppear { held().appear() }
            .onDisappear { hold?.disappear() }
            .onChange(of: refers, initial: true) { _, refers in held().want(refers ? thread : nil) }
    }

    private func held() -> PairedHold<String> {
        if let hold { return hold }
        let store = store
        let made = PairedHold<String>(take: { store.list(artifactsOf: $0) }, give: { store.unlist(artifactsOf: $0) })
        hold = made
        return made
    }
}

/// A preview's two holds of the store, paired with its showing (``PairedHold``): the artifact kept while it shows (read alone
/// again after a break), and its bytes while it shows and wants them, with whether the person pressed Download.
@MainActor
final class ArtifactPreviewHolds {
    struct Bytes: Equatable {
        let artifact: Artifact?
        let asked: Bool
    }

    private let kept: PairedHold<String>
    private let bytes: PairedHold<Bytes>
    private let artifact: String

    init(artifact: String, store: any ArtifactHolding) {
        self.artifact = artifact
        kept = PairedHold(take: { store.keep(artifact: $0) }, give: { store.release(artifact: $0) })
        bytes = PairedHold(take: { if let held = $0.artifact { store.open(bytesOf: held, asked: $0.asked) } }, give: { if let held = $0.artifact { store.close(bytesOf: held.id) } })
        kept.want(artifact)
    }

    func appear() {
        kept.appear()
        bytes.appear()
    }

    func disappear() {
        bytes.disappear()
        kept.disappear()
    }

    func want(_ wanted: Bytes?) {
        bytes.want(wanted?.artifact == nil ? nil : wanted)
    }
}

/// What a preview holds of the store: its artifact kept, and its bytes opened and closed.
@MainActor
protocol ArtifactHolding: AnyObject {
    func keep(artifact id: String)
    func release(artifact id: String)
    func open(bytesOf artifact: Artifact, asked: Bool)
    func close(bytesOf id: String)
}

extension SessionStore: ArtifactHolding {}
