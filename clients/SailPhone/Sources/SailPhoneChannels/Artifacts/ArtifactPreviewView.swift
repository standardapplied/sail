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

    /// Which of its states the page stands in, whatever its part come: what one state fading into the next follows, so the bytes
    /// arriving move nothing but their line.
    var step: Int {
        switch self {
        case .reading: 0
        case .gone: 1
        case .failed: 2
        case .large: 3
        case .arriving: 4
        case .shown: 5
        }
    }

    /// Whether the page holds the bytes now: once the artifact is held, unless it waits for Download or the server said it is gone
    /// (which the store keeps said, a refusal of its bytes too, so nothing is fetched in the background of a gone page).
    var fetches: Bool {
        switch self {
        case .reading, .large, .gone: false
        case .failed, .arriving, .shown: true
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
    /// A refused kind of file the person pressed Share on, asked to confirm (``ShareConfirmation``).
    @State private var confirming: ArtifactViewer.Refused?
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss

    /// The confirmation to share a refused file goes up once its bytes are here: the launch asked for it.
    private let confirmsShare: Bool

    public init(session: PhoneSession, artifact: String) {
        self.init(session: session, artifact: artifact, confirmsShare: false)
    }

    init(session: PhoneSession, artifact: String, confirmsShare: Bool) {
        self.session = session
        self.artifact = artifact
        self.confirmsShare = confirmsShare
    }

    public var body: some View {
        let _ = session.watch([.artifacts, .downloads, .connection])
        let preview = session.store.artifactPreview(artifact)
        let page = ArtifactPage(preview, asked: asked)
        ZStack {
            content(page, preview)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(page.step)
                .arrives()
        }
        .easesSteps(on: page.step)
        .overlay(alignment: .top) {
            if case let .arriving(part) = page { ArrivingBar(part: part) }
        }
        .background(Color(look.ground))
        .barTitle(preview.row?.title.text ?? " ")
        .toolbar { bar(preview, page) }
        .onAppear { holds(for: session.store).appear() }
        // Covered by a page pushed over it, or its tab switched away, it is still on a stack and keeps its file; popped, it is on
        // none, and gives it back. The shell's paths say which (``PhoneShellModel/holds(_:)``), as the page goes.
        .onDisappear { holds?.disappear(onStack: shell?.holds(.artifact(artifact)) == true) }
        .onChange(of: page.fetches ? preview.artifact.map { ArtifactPreviewHolds.Bytes($0, asked: asked) } : nil, initial: true) { _, bytes in
            holds(for: session.store).want(bytes)
        }
        .onChange(of: page, initial: true) { _, page in
            if confirmsShare, case let .shown(_, .refused(refused)) = page, confirming == nil { confirming = refused }
        }
        .sheet(item: $confirming) { refused in
            if case let .shown(file, _) = page { ShareConfirmation(refused: refused, file: file) { confirming = nil } }
        }
        .onChange(of: session.store.artifactDeleted(artifact)) { _, deleted in if deleted { dismiss() } }
        .refusal(preview.refused) { id in session.store.letGoDelete(of: id) }
        .haptic(.done, trigger: session.store.artifactDeleted(artifact)) { _, deleted in deleted }
        .haptic(.refused, trigger: preview.refused) { _, refused in refused != nil }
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
            case let .refused(refused):
                summary(preview, kind: ArtifactWords.title(of: refused)) {
                    Text(ArtifactWords.notOpened).sailText(.small).foregroundStyle(Color(look.textSecondary))
                    Button(ArtifactWords.share) { confirming = refused }
                        .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                        .fixedSize()
                        .accessibilityIdentifier("artifact-share-refused")
                }
            }
        }
    }

    /// The artifact said where its bytes are not shown: its kind's glyph, its title and its line, centred, and what may follow; for a
    /// kind of file the app refuses, what that kind is, over its title.
    private func summary(_ preview: ArtifactPreview, kind: String? = nil, @ViewBuilder then: () -> some View) -> some View {
        VStack(spacing: Look.Space.m) {
            if let row = preview.row {
                Image(systemName: ArtifactGlyph.symbol(row.kind).rawValue)
                    .sailSymbol(ArtifactPreviewMeasure.glyph)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
                VStack(spacing: Look.Space.xs) {
                    if let kind { Text(kind).sailTitle(.heading).foregroundStyle(Color(look.text)) }
                    Text(row.title.text).sailText(.labelStrong).foregroundStyle(Color(look.text)).multilineTextAlignment(.center)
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
            if case let .shown(_, .refused(refused)) = page {
                Button { confirming = refused } label: { BarSymbol.share.image }
                    .tip(ArtifactWords.share)
                    .accessibilityIdentifier("artifact-share")
            } else if case let .shown(file, _) = page {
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
    /// The bytes wanted: the same while the artifact's id, its hash and whether Download was pressed are, whatever else of the
    /// artifact changes (a rename refetches nothing).
    struct Bytes: Equatable {
        let artifact: Artifact
        let asked: Bool

        init(_ artifact: Artifact, asked: Bool) {
            self.artifact = artifact
            self.asked = asked
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            (lhs.artifact.id, lhs.artifact.contentHash, lhs.asked) == (rhs.artifact.id, rhs.artifact.contentHash, rhs.asked)
        }
    }

    private let kept: PairedHold<String>
    private let bytes: PairedHold<Bytes>
    private let artifact: String

    init(artifact: String, store: any ArtifactHolding) {
        self.artifact = artifact
        kept = PairedHold(take: { store.keep(artifact: $0) }, give: { store.release(artifact: $0) })
        bytes = PairedHold(take: { store.open(bytesOf: $0.artifact, asked: $0.asked) }, give: { store.close(bytesOf: $0.artifact.id) })
        kept.want(artifact)
    }

    func appear() {
        kept.appear()
        bytes.appear()
    }

    /// The page went out of sight: still on a stack (covered, or its tab switched away) it keeps both holds, so coming back fetches
    /// nothing; on none (popped) it gives both back.
    func disappear(onStack: Bool) {
        guard !onStack else { return }
        bytes.disappear()
        kept.disappear()
    }

    func want(_ wanted: Bytes?) {
        bytes.want(wanted)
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

extension ArtifactViewer.Refused: Identifiable {
    public var id: String { rawValue }
}

/// Before a file the app refuses to open is shared: what it is in plain words, a quiet Cancel and an ink Share. A short sheet.
struct ShareConfirmation: View {
    let refused: ArtifactViewer.Refused
    let file: URL
    let done: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(ArtifactWords.shareTitle).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
            Text(ArtifactWords.shareWords(refused)).sailText(.body).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Look.Space.s) {
                Button(ArtifactWords.cancel, action: done)
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                ShareLink(item: file) { Text(ArtifactWords.share).frame(maxWidth: .infinity) }
                    .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                    .accessibilityIdentifier("artifact-share-confirmed")
            }
            .padding(.top, Look.Space.s)
        }
        .padding(Look.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sailSheet(.fitted(first: ArtifactPreviewMeasure.confirmation), grabber: false)
        .accessibilityIdentifier("artifact-share-confirmation")
    }
}
