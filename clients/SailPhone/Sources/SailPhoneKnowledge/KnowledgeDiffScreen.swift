import SailAPI
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What changed in a knowledge file from one revision to another (WIRE.md 4zu), the server's hunks drawn as a workspace file's diff is
/// (the phone's own hunk view: numbers before and now, an added line on the quiet fill, a removed one struck through): the file's name
/// over what it is in the bar ("Their change" from the editor's notice of someone else's write; who wrote a version and when, from its
/// history), how many lines were added and removed under it. Read once as it shows; lines of the page's shape while it is read.
///
/// A version opened from the history, where it may be restored (``KnowledgeVersion/restores``, and no newer revision than the history
/// listed was told since: ``restorable``), has More at the bar's end holding Restore this version, asked first in words that say
/// whether anything goes (at the server's cap the oldest kept version does): it writes that version back as the file's newest (WIRE.md
/// 4zw, AA2), busy in place, and on success the page goes back to the file's page already under it, at its new revision; a refusal is
/// said under the bar in the server's words. Its name follows a rename the hub was told of.
struct KnowledgeDiffScreen: View {
    let hub: KnowledgeHub
    let file: String
    let path: String
    let from: Int
    let to: Int
    /// The version shown, from a file's history: the file and what its history said of it. Nil for someone else's change.
    var version: (file: KnowledgeFileName, shown: KnowledgeVersion)?
    var launch = KnowledgeLaunch()
    @State private var facts: DiffFacts?
    @State private var failure: String?
    @State private var asksRestore = false
    @State private var restoring = false
    @State private var refusal: String?
    @State private var launched = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let name = DiffFacts.split(hub.seen.path(file) ?? path).name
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
            Text(version?.shown.capped == true ? KnowledgeWords.restoreNoteCapped : KnowledgeWords.restoreNote)
        }
        .task {
            if facts == nil { await load() }
            guard !launched, restorable else { return }
            launched = true
            if launch.restores { restore() } else if launch.restoreAsked { asksRestore = true }
        }
        .accessibilityIdentifier("knowledge-diff-page")
    }

    @ToolbarContentBuilder private func bar(_ name: String) -> some ToolbarContent {
        KnowledgeHead(title: name, detail: version?.shown.detail ?? KnowledgeWords.theirChange)
        if restorable || restoring {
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

    /// Whether Restore is offered: a version the history said may be restored, while the file is not known at a newer revision than the
    /// history listed (a restore would write over a change the person has not seen; restoring itself moves it, so none is offered twice).
    private var restorable: Bool {
        guard let version, version.shown.restores else { return false }
        return (hub.seen.revision(file) ?? version.shown.newest) <= version.shown.newest
    }

    /// Writes this version back as the newest; once it took, the page goes back to the file's page under it, and a toast says so.
    @Environment(\.toasts) private var toasts

    private func restore() {
        guard let named = version?.file, restorable, !restoring, let client = hub.reach() else { return }
        restoring = true
        refusal = nil
        Task {
            do throws(SailError) {
                let restored = try await client.send(try .restoreKnowledge(named.id, revision: to))
                hub.saved(restored.file)
                if !Self.backToFile(named, in: shell) { dismiss() }
                toasts?.show(KnowledgeToastWords.restored)
            } catch {
                refusal = KnowledgeSaid.words(error)
            }
            restoring = false
        }
    }

    /// Goes back to `named`'s page where it stands under this one, never pushing another; whether it did.
    @discardableResult
    static func backToFile(_ named: KnowledgeFileName, in shell: PhoneShellModel?) -> Bool {
        let page = PhoneDestination.knowledge(.file(named.scope, id: named.id))
        guard let shell, shell.holds(page) else { return false }
        shell.push(page)
        return true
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
