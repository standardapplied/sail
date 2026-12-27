import SailAPI
import SailDesign
import SailPanels
import SailPhoneComputer
import SailTouchLook
import SwiftUI

/// What changed in a knowledge file from one revision to another (WIRE.md 4zu), the server's hunks drawn as a workspace file's diff is
/// (the phone's own hunk view: numbers before and now, an added line on the quiet fill, a removed one struck through): the file's name
/// over "Their change" in the bar, how many lines were added and removed under it. Opened from the editor's notice of someone else's
/// write. Read once as it shows; lines of the page's shape while it is read.
struct KnowledgeDiffScreen: View {
    let hub: KnowledgeHub
    let file: String
    let path: String
    let from: Int
    let to: Int
    @State private var facts: DiffFacts?
    @State private var failure: String?
    @Environment(\.look) private var look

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
        .background(Color(look.surface).ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KnowledgeHead(title: name, detail: KnowledgeWords.theirChange) }
        .task { if facts == nil { await load() } }
        .accessibilityIdentifier("knowledge-diff-page")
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
