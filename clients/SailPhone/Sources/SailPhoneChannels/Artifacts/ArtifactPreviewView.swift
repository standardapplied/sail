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
    /// Its bytes written, shown as ``ArtifactShow`` says.
    case shown(URL, ArtifactShow)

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
        case let .written(file)?: self = .shown(file, ArtifactShow(artifact))
        case let .failed(error)?: self = .failed(error.description, again: error.mayTryAgain)
        case let .arriving(received, told)?:
            let whole = told ?? artifact.sizeBytes
            self = .arriving(whole > 0 ? Double(received) / Double(whole) : 0)
        case nil: self = artifact.sizeBytes > ArtifactShow.fetchLimit && !asked ? .large : .arriving(0)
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
/// the text view or a page with no script (``ArtifactShow``). Share in the bar once the bytes are here; More holds Copy link where it
/// was exported and Delete for its owner. Gone, failed and too large are said in place, the server's words where it gave them.
public struct ArtifactPreviewView: View {
    let session: PhoneSession
    let artifact: String
    /// The person asked for the bytes of one too large to fetch unasked.
    @State private var asked = false
    /// The bytes held for this page, given back as it goes.
    @State private var holding: Artifact?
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
            .task(id: artifact) { session.store.read(artifact: artifact) }
            .onChange(of: page.fetches ? preview.artifact : nil, initial: true) { _, held in hold(held) }
            .onChange(of: session.store.artifactDeleted(artifact)) { _, deleted in if deleted { dismiss() } }
            .onDisappear { hold(nil) }
            .refusal(preview.refused) { id in session.store.letGoDelete(of: id) }
            .confirmationDialog(ArtifactWords.deleteTitle, isPresented: $deleting, titleVisibility: .visible) {
                Button(ArtifactWords.delete, role: .destructive) { session.store.delete(artifact: artifact) }
            } message: {
                Text(ArtifactWords.deleteWords)
            }
            .accessibilityIdentifier("artifact-preview")
    }

    /// The bytes of `held` held for this page, those of any other let go: one hold a page, given back as it goes.
    private func hold(_ held: Artifact?) {
        guard held?.id != holding?.id || held?.contentHash != holding?.contentHash else { return }
        if let holding { session.store.close(bytesOf: holding.id) }
        holding = held
        if let held { session.store.open(bytesOf: held) }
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
        case let .shown(file, show):
            switch show {
            case .quickLook: QuickLookView(file: file).ignoresSafeArea(edges: .bottom)
            case .text: TextFileView(file: file)
            case .page: SafePage(file: file).ignoresSafeArea(edges: .bottom)
            case .none:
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
        if let held = preview.artifact { session.store.fetchAgain(bytesOf: held) } else { session.store.retry(.artifact(artifact)) }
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
    @State private var listed = false

    func body(content: Content) -> some View {
        content
            .onChange(of: refers, initial: true) { _, refers in
                guard refers, !listed else { return }
                listed = true
                store.list(artifactsOf: thread)
            }
            .onDisappear {
                guard listed else { return }
                listed = false
                store.unlist(artifactsOf: thread)
            }
    }
}
