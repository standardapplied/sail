import SailAPI
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What changed in a knowledge file from one revision to another (WIRE.md 4zu), the server's hunks drawn as a workspace file's diff is
/// (the phone's own hunk view: numbers before and now, an added line on the quiet fill, a removed one struck through): the file's name
/// over `detail` in the bar ("Their change" from the editor's notice of someone else's write; who wrote a version and when, from its
/// history), how many lines were added and removed under it. Read once as it shows; lines of the page's shape while it is read.
///
/// A version opened from the history, where the person may write the file (`restores`), has More at the bar's end holding Restore
/// this version (asked first): it writes that version back as the file's newest (WIRE.md 4zw, AA2), busy in place, and on success the
/// file's page shows again at its new revision; a refusal is said under the bar in the server's words.
struct KnowledgeDiffScreen: View {
    let hub: KnowledgeHub
    let file: String
    let path: String
    let from: Int
    let to: Int
    var detail = KnowledgeWords.theirChange
    var restores: KnowledgeFileName?
    var launch = KnowledgeLaunch()
    @State private var facts: DiffFacts?
    @State private var failure: String?
    @State private var asksRestore = false
    @State private var restoring = false
    @State private var refusal: String?
    @State private var launched = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    var body: some View {
        let name = DiffFacts.split(path).name
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let facts {
                    if let summary = facts.summary {
                        Text(summary)
                            .sailText(.small)
                            .foregroundStyle(Color(look.textSecondary))
                            .padding(.horizontal, Look.Space.xl)
                            .accessibilityIdentifier("knowledge-diff-summary")
                    }
                    switch facts.body {
                    case let .hunks(hunks): ForEach(hunks) { HunkView(hunk: $0) }
                    case let .none(words), let .tooLarge(words): PageLine(words: words)
                    }
                } else if let failure {
                    PageLine(words: failure, error: true)
                    Button(Said.tryAgain) { Task { await load() } }
                        .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                        .fixedSize()
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.m)
                } else {
                    TouchLoader(Array(repeating: .list(level: 0, glyph: false), count: 8), waitsOn: "Waiting for the server", said: KnowledgeWords.readingDiff)
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.m)
                }
            }
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let refusal { PageLine(words: refusal, error: true).padding(.bottom, Look.Space.s).accessibilityIdentifier("knowledge-restore-refused") }
        }
        .background(Color(look.surface).ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { bar(name) }
        .confirmationDialog(KnowledgeWords.restoreAsk, isPresented: $asksRestore, titleVisibility: .visible) {
            Button(KnowledgeWords.restoreButton) { restore() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(KnowledgeWords.restoreNote)
        }
        .task {
            if facts == nil { await load() }
            guard !launched, restores != nil else { return }
            launched = true
            if launch.restores { restore() } else if launch.restoreAsked { asksRestore = true }
        }
        .accessibilityIdentifier("knowledge-diff-page")
    }

    @ToolbarContentBuilder private func bar(_ name: String) -> some ToolbarContent {
        KnowledgeHead(title: name, detail: detail)
        if restores != nil {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(KnowledgeWords.restore, systemImage: Symbol.routine.rawValue) { asksRestore = true }
                        .accessibilityIdentifier("knowledge-restore")
                } label: {
                    if restoring { ProgressView().controlSize(.small) } else { BarSymbol.more.image }
                }
                .disabled(restoring)
                .tip(KnowledgeWords.more)
                .accessibilityLabel(restoring ? KnowledgeWords.restoring : KnowledgeWords.more)
                .accessibilityIdentifier("knowledge-version-more")
            }
        }
    }

    /// Writes this version back as the newest; the file's page shows again, at its new revision, once it took.
    private func restore() {
        guard let named = restores, !restoring, let client = hub.reach() else { return }
        restoring = true
        refusal = nil
        Task {
            do throws(SailError) {
                let restored = try await client.send(try .restoreKnowledge(named.id, revision: to))
                hub.saved(restored.file)
                shell?.push(.knowledge(.file(named.scope, id: named.id)))
            } catch {
                refusal = KnowledgeSaid.words(error)
            }
            restoring = false
        }
    }

    private func load() async {
        guard let client = hub.reach() else { return }
        failure = nil
        do throws(SailError) {
            facts = DiffFacts(knowledge: try await client.send(.knowledgeDiff(file, from: from, to: to)))
        } catch {
            failure = KnowledgeSaid.words(error)
        }
    }
}
