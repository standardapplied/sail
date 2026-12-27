import SailAPI
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneSession
import SailPhoneShell
import SailTouchChat
import SailTouchLook
import SwiftUI

/// One knowledge file, read (WIRE.md 4zu): its name over who changed it last and when in the bar; Markdown drawn as the app draws a
/// message's words, a comma- or tab-separated file as a table, anything else in the code face; a long file read a window of lines at a
/// time as it scrolls. Where the person may write it, one glass group at the bar's end: Edit, and More, which holds Delete (asked
/// first: it goes to the server's trash for 30 days). Read again when the stream says it changed; gone, said so.
struct KnowledgeFileScreen: View {
    let session: PhoneSession
    let hub: KnowledgeHub
    let scope: KnowledgeScope
    let id: String
    let reach: KnowledgeReach
    @State private var read: KnowledgeFileRead?
    @State private var asksDelete = false
    /// The launch asks the delete once the file is read.
    @State private var deletesOnRead: Bool
    @State private var deleting = false
    @State private var refusal: String?
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss

    init(session: PhoneSession, hub: KnowledgeHub, scope: KnowledgeScope, id: String, reach: KnowledgeReach, deleting: Bool) {
        self.session = session
        self.hub = hub
        self.scope = scope
        self.id = id
        self.reach = reach
        _deletesOnRead = State(initialValue: deleting)
    }

    var body: some View {
        let file = read?.file
        let name = file.map { DiffFacts.split($0.path).name } ?? " "
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let refusal {
                    PageLine(words: refusal, error: true).padding(.bottom, Look.Space.s).accessibilityIdentifier("knowledge-file-refused")
                }
                content
            }
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(look.surface).ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            KnowledgeHead(title: name, detail: file.map { Self.detail($0) })
            if let file, reach.writes(protected: file.protected), read?.state == .read {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { shell?.push(.knowledge(.edit(scope, file: file.id, path: file.path))) } label: { BarSymbol.edit.image }
                        .tip(KnowledgeWords.edit)
                        .accessibilityLabel(KnowledgeWords.edit)
                        .accessibilityIdentifier("knowledge-edit")
                    Menu {
                        Button(KnowledgeWords.delete, systemImage: Symbol.trash.rawValue, role: .destructive) { asksDelete = true }
                            .accessibilityIdentifier("knowledge-delete")
                    } label: { BarSymbol.more.image }
                        .tip("More")
                        .accessibilityIdentifier("knowledge-file-more")
                }
            }
        }
        .confirmationDialog(KnowledgeWords.deleteAsk(name), isPresented: $asksDelete, titleVisibility: .visible) {
            Button(KnowledgeWords.delete, role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(KnowledgeWords.deleteNote)
        }
        .onChange(of: read?.state == .read) { _, shown in
            guard shown, deletesOnRead else { return }
            deletesOnRead = false
            asksDelete = true
        }
        .onAppear {
            hub.watch(session)
            if read == nil { read = hub.file(id) }
        }
        .accessibilityIdentifier("knowledge-file-page")
    }

    static func detail(_ file: KnowledgeFile) -> String {
        KnowledgeWords.line(file, now: Date(), timeZone: .current)
    }

    @ViewBuilder private var content: some View {
        switch read?.state {
        case .read?:
            Group { words }.transition(TouchLoader.arrival(arrived))
            if read?.nextLine != nil {
                TouchSkeletonRows(Array(repeating: .list(level: 0, glyph: false), count: 3))
                    .padding(.horizontal, Look.Space.xl)
                    .onAppear { read?.more() }
            }
        case let .failed(words)?:
            KnowledgeLack(title: KnowledgeWords.fileUnread, words: words, action: Said.tryAgain) { read?.refresh() }
        case .gone?:
            KnowledgeLack(title: KnowledgeWords.gone, words: KnowledgeWords.goneNote).accessibilityIdentifier("knowledge-file-gone")
        case .reading?, nil:
            TouchLoader(Array(repeating: .list(level: 0, glyph: false), count: 8), waitsOn: "Waiting for the server", said: KnowledgeWords.readingFile) { arrived = true }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.l)
        }
    }

    @ViewBuilder private var words: some View {
        let text = read?.content ?? ""
        switch KnowledgeKind(read?.file?.path ?? "") {
        case .markdown:
            MessageText(text)
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.s)
                .accessibilityIdentifier("knowledge-markdown")
        case let .table(separator):
            KnowledgeTableView(rows: KnowledgeTable.rows(of: text, separator: separator))
                .padding(.top, Look.Space.s)
        case .text:
            KnowledgeTextView(lines: text.split(separator: "\n", omittingEmptySubsequences: false))
                .padding(.top, Look.Space.s)
                .textSelection(.enabled)
                .accessibilityIdentifier("knowledge-text")
        }
    }

    private func delete() {
        guard let file = read?.file, !deleting, let client = hub.reach() else { return }
        deleting = true
        refusal = nil
        Task {
            do throws(SailError) {
                _ = try await client.send(.deleteKnowledge(file.id))
                dismiss()
                hub.deleted(file)
            } catch {
                refusal = KnowledgeSaid.words(error)
            }
            deleting = false
        }
    }
}
