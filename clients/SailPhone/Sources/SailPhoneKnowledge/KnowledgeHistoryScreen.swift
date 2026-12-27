import SailAPI
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A knowledge file's history (WIRE.md 4zw, AA1): "History" over the file's name in the bar, then its versions newest first, no rules
/// between them, each its author's mark (an agent's square where the channels held name the author an agent, else a person's disc),
/// its summary only where one was given, and who wrote it and when. A version opens what it changed against the one before (the
/// phone's diff page), where it can be restored unless it is the newest or the person may not write the file; the oldest kept has
/// none before it and opens nothing. Where the list is the most the
/// server keeps, one quiet line says so at its foot. Read once as it shows, the page's shape standing while it is read.
struct KnowledgeHistoryScreen: View {
    let session: PhoneSession
    let hub: KnowledgeHub
    let file: KnowledgeFileName
    let reach: KnowledgeReach
    @State private var read: KnowledgeHistoryRead?
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    var body: some View {
        let name = DiffFacts.split(hub.seen.path(file.id) ?? file.path).name
        let history = read?.versions.map { (versions: KnowledgeRevisions) -> KnowledgeHistory in
            KnowledgeHistory(versions, agents: Self.agents(session.store.members), now: Date())
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let history {
                    Group {
                        ForEach(history.rows) { row in versionRow(row, of: history) }
                        if history.capped {
                            PageLine(words: KnowledgeWords.kept).accessibilityIdentifier("knowledge-history-kept")
                        }
                    }
                    .transition(TouchLoader.arrival(arrived))
                } else if let failure = read?.failure {
                    KnowledgeLack(title: KnowledgeWords.historyUnread, words: failure, action: Said.tryAgain) { read?.refresh() }
                } else {
                    TouchLoader(Array(repeating: .page(glyph: true), count: 6), waitsOn: "Waiting for the server", said: KnowledgeWords.readingHistory) { arrived = true }
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.s)
                }
            }
            .padding(.top, Look.Space.xs)
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .refreshable { await read?.reload() }
        .background(Color(look.surface).ignoresSafeArea())
        .navigationTitle(KnowledgeWords.history)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { KnowledgeHead(title: KnowledgeWords.history, detail: name) }
        .onAppear {
            if let read { read.refresh() } else { read = hub.history(file.id) }
        }
        .accessibilityIdentifier("knowledge-history-page")
    }

    @ViewBuilder private func versionRow(_ row: KnowledgeHistory.Row, of history: KnowledgeHistory) -> some View {
        if let before = row.before {
            let restores = Self.restores(row, of: history, writes: reach.writes(protected: file.protected), seen: hub.seen.revision(file.id))
            let shown = KnowledgeVersion(from: before, to: row.id, detail: row.detail, newest: history.newest ?? row.id, capped: history.capped, restores: restores)
            Button { shell?.push(.knowledge(.version(file, shown))) } label: {
                KnowledgeVersionRow(row: row) { Chevron() }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("knowledge-version-\(row.id)")
        } else {
            KnowledgeVersionRow(row: row) { EmptyView() }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("knowledge-version-\(row.id)")
        }
    }

    /// Whether `row` may be restored: not the newest, by a person who may write the file, and only while no newer revision than the list
    /// shows was told since it was read.
    static func restores(_ row: KnowledgeHistory.Row, of history: KnowledgeHistory, writes: Bool, seen: Int?) -> Bool {
        !row.newest && writes && !history.stale(at: seen)
    }

    /// The ids the channels held name agents: the person's own and the company's.
    static func agents(_ members: [String: [Member]]) -> Set<String> {
        var found: Set<String> = []
        for listed in members.values {
            for member in listed where member.kind == .known(.agent) || member.kind == .known(.companyAgent) { found.insert(member.id) }
        }
        return found
    }
}

/// One version in a file's history: its author's mark, its summary over who wrote it and when (one line where it has no summary), and
/// what stands at its end.
struct KnowledgeVersionRow<Trail: View>: View {
    let row: KnowledgeHistory.Row
    @ViewBuilder let trail: () -> Trail
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            mark
            VStack(alignment: .leading, spacing: 0) {
                if let summary = row.summary {
                    Text(summary)
                        .sailText(.label)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(1)
                }
                Text(row.detail)
                    .sailText(row.summary == nil ? .label : .small)
                    .foregroundStyle(Color(row.summary == nil ? look.text : look.textSecondary))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trail()
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, Look.Space.xs)
        .frame(minHeight: row.summary == nil ? Look.Size.bar : Look.Size.rowTwoLine)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var mark: some View {
        switch row.mark {
        case let .agent(name): AgentMark(name: name)
        case let .person(name): PersonDisc(name: name)
        case .none: MarkSpace()
        }
    }
}

/// The room an author's mark stands in, held empty where the server named no one.
private struct MarkSpace: View {
    @ScaledMetric(relativeTo: .body) private var side = Look.Size.avatar

    var body: some View {
        Color.clear.frame(width: side, height: side).accessibilityHidden(true)
    }
}
