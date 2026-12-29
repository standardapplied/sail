import SailAPI
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneSession
import SailPhoneShell
import SailTouchChat
import SailTouchEditor
import SailTouchLook
import SwiftUI

/// One knowledge file, read (WIRE.md 4zu): its name over who changed it last and when in the bar, and a table's rows once every row is
/// read; Markdown drawn block by block at a document's scale (``DocumentBlockView``), a comma- or tab-separated file as a table that is
/// the page's own scroll both ways, anything else in the code face a line at a time; each parsed off the main actor as its windows of
/// lines arrive, a quiet Show more at the foot while lines are left; a table the person may write has Add row at the page's foot, which
/// asks the row on a sheet (``KnowledgeRowSheet``). One glass group at the bar's end: History, its versions; and where
/// the person may write it, Edit, and More, which holds Rename (a sheet, ``KnowledgeRenameSheet``) and Delete (asked first: it goes to
/// the server's trash for 30 days), busy in place while it runs. Read again when the stream says it changed; gone, said so.
struct KnowledgeFileScreen: View {
    let session: PhoneSession
    let hub: KnowledgeHub
    let scope: KnowledgeScope
    let id: String
    let reach: KnowledgeReach
    let launch: KnowledgeLaunch
    @State private var read: KnowledgeFileRead?
    @State private var asksDelete = false
    /// The launch asks the delete once the file is read.
    @State private var deletesOnRead: Bool
    @State private var deleting = false
    @State private var moreAsked = false
    @State private var refusal: String?
    @State private var arrived = false
    @State private var addingRow = false
    @State private var rowAsked = false
    @State private var renaming = false
    @State private var renameAsked = false
    /// Someone else's change a rename was told of, opened once its sheet has gone, and the name typed then, for the sheet asked again.
    @State private var theirChange: KnowledgeNotice?
    @State private var keptName: String?
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toasts) private var toasts

    init(session: PhoneSession, hub: KnowledgeHub, scope: KnowledgeScope, id: String, reach: KnowledgeReach, launch: KnowledgeLaunch) {
        self.session = session
        self.hub = hub
        self.scope = scope
        self.id = id
        self.reach = reach
        self.launch = launch
        _deletesOnRead = State(initialValue: launch.deleting)
    }

    var body: some View {
        let file = read?.file
        let name = file.map { DiffFacts.split($0.path).name } ?? " "
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let refusal { PageLine(words: refusal, error: true).padding(.bottom, Look.Space.s).accessibilityIdentifier("knowledge-file-refused") }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { addRow(file) }
            .background(Color(look.ground).ignoresSafeArea())
            .sheet(isPresented: $renaming, onDismiss: seeTheirChange) {
                if let file {
                    let typed = keptName ?? launch.renameTyped
                    KnowledgeRenameSheet(file: file, admin: reach.admin, hub: hub, typed: typed, renames: launch.renames && keptName == nil) { (notice: KnowledgeNotice, name: String) in
                        theirChange = notice
                        keptName = name
                        renaming = false
                    } done: {
                        renaming = false
                    }
                }
            }
            .sheet(isPresented: $addingRow) {
                if let file, let columns = header {
                    KnowledgeRowSheet(file: file, columns: columns, hub: hub, typed: launch.rowTyped, adds: launch.rowAdds) { addingRow = false }
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { bar(file, name: name) }
            .confirmationDialog(KnowledgeWords.deleteAsk(name), isPresented: $asksDelete, titleVisibility: .visible) {
                Button(KnowledgeWords.delete, role: .destructive) { delete() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(KnowledgeWords.deleteNote)
            }
            .onChange(of: read?.state == .read) { _, shown in
                guard shown else { return }
                if launch.readsMore, !moreAsked {
                    moreAsked = true
                    read?.more()
                }
                if launch.renameTyped != nil, !renameAsked {
                    renameAsked = true
                    renaming = true
                }
                guard deletesOnRead else { return }
                deletesOnRead = false
                asksDelete = true
            }
            .onChange(of: header != nil) { _, has in
                guard has, launch.addsRow, !rowAsked else { return }
                rowAsked = true
                addingRow = true
            }
            .onAppear {
                hub.watch(session)
                if read == nil { read = hub.file(id) }
            }
            .accessibilityIdentifier("knowledge-file-page")
    }

    @ToolbarContentBuilder private func bar(_ file: KnowledgeFile?, name: String) -> some ToolbarContent {
        KnowledgeHead(title: name, detail: file.map { detail($0) })
        if let file, read?.state == .read {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { shell?.push(.knowledge(.history(Self.named(file, scope: scope)))) } label: { BarSymbol.history.image }
                    .disabled(deleting)
                    .tip(KnowledgeWords.history)
                    .accessibilityLabel(KnowledgeWords.history)
                    .accessibilityIdentifier("knowledge-history")
                if reach.writes(protected: file.protected) {
                    if KnowledgeDraft.edits(file) {
                        Button { shell?.push(.knowledge(.edit(scope, file: file.id, path: file.path))) } label: { BarSymbol.edit.image }
                            .disabled(deleting)
                            .tip(KnowledgeWords.edit)
                            .accessibilityLabel(KnowledgeWords.edit)
                            .accessibilityIdentifier("knowledge-edit")
                    }
                    more
                }
            }
        }
    }

    /// The sheet went: the change a rename was told of opens (what the file became from the revision the person saw), the name typed
    /// kept for Rename asked again; gone any other way, nothing is kept.
    private func seeTheirChange() {
        guard let notice = theirChange, let file = read?.file else {
            keptName = nil
            return
        }
        theirChange = nil
        shell?.push(.knowledge(.diff(file: file.id, path: notice.now ?? file.path, from: notice.from, to: notice.to)))
    }

    /// A table's header, once its first window is parsed: the columns a row added holds.
    private var header: [String]? {
        Self.header(read?.shown)
    }

    /// The header of a table shown, where it names at least one column: an empty header row offers no row to add.
    static func header(_ shown: KnowledgeShown?) -> [String]? {
        guard case let .table(rows)? = shown, let first = rows.first else { return nil }
        guard first.contains(where: { (cell: String) -> Bool in !cell.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        return first
    }

    /// Add row, the page's primary at its foot, on a table the person may write: a toast stands above it.
    @ViewBuilder private func addRow(_ file: KnowledgeFile?) -> some View {
        if let file, read?.state == .read, header != nil, reach.writes(protected: file.protected) {
            Button { addingRow = true } label: { Text(KnowledgeWords.addRow).frame(maxWidth: .infinity) }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(deleting)
                .padding(.horizontal, Look.Space.l)
                .padding(.top, Look.Space.s)
                .padding(.bottom, Look.Space.s)
                .background(Color(look.ground).ignoresSafeArea())
                .toastFloor()
                .accessibilityIdentifier("knowledge-add-row")
        }
    }

    /// The file as the pages over it name it.
    static func named(_ file: KnowledgeFile, scope: KnowledgeScope) -> KnowledgeFileName {
        KnowledgeFileName(scope: scope, id: file.id, path: file.path, protected: file.protected)
    }

    /// More: what else the person may do to the file.
    private var more: some View {
        Menu {
            Button(KnowledgeWords.rename, systemImage: Symbol.pencil.rawValue) { renaming = true }
                .accessibilityIdentifier("knowledge-rename-open")
            Button(KnowledgeWords.delete, systemImage: Symbol.trash.rawValue, role: .destructive) { asksDelete = true }
                .accessibilityIdentifier("knowledge-delete")
        } label: {
            BarSymbol.more.image.busy(deleting, side: TouchBusyMark.bar)
        }
        .disabled(deleting)
        .tip(KnowledgeWords.more)
        .accessibilityLabel(deleting ? KnowledgeWords.deleting : KnowledgeWords.more)
        .accessibilityIdentifier("knowledge-file-more")
    }

    /// Who changed it and when, and how many rows a table holds once every row is read and parsed.
    private func detail(_ file: KnowledgeFile) -> String {
        let line = KnowledgeWords.line(file, now: Date(), timeZone: .current)
        guard read?.whole == true, case let .table(rows)? = read?.shown, let counted = KnowledgeWords.rows(rows.count - 1) else { return line }
        return line + " · " + counted
    }

    @ViewBuilder private var content: some View {
        switch read?.state {
        case .read?:
            shown.transition(TouchLoader.arrival(arrived))
        case let .failed(words)?:
            ScrollView { KnowledgeLack(title: KnowledgeWords.fileUnread, words: words, action: Said.tryAgain) { read?.refresh() } }
                .transition(TouchLoader.arrival(arrived))
        case .gone?:
            ScrollView { KnowledgeLack(title: KnowledgeWords.gone, words: KnowledgeWords.goneNote).accessibilityIdentifier("knowledge-file-gone") }
                .transition(TouchLoader.arrival(arrived))
        case .reading?, nil:
            reading
        }
    }

    private var reading: some View {
        ScrollView {
            TouchLoader(Array(repeating: .list(level: 0, glyph: false), count: 8), waitsOn: "Waiting for the server", said: KnowledgeWords.readingFile) { arrived = true }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.l)
        }
    }

    @ViewBuilder private var shown: some View {
        switch read?.shown {
        case let .markdown(blocks)?:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MarkdownGap.block) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in DocumentBlockView(block, first: index == 0).equatable() }
                    foot(inset: 0)
                }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.s)
                .padding(.bottom, Look.Space.xxl)
                .textSelection(.enabled)
                .accessibilityIdentifier("knowledge-markdown")
            }
        case let .table(rows)?:
            KnowledgeTableView(rows: rows, anchor: Self.anchor(launch)) { foot(inset: Look.Space.s) }
        case let .text(lines)?:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    KnowledgeTextView(lines: lines)
                    foot()
                }
                .padding(.top, Look.Space.s)
                .padding(.bottom, Look.Space.xxl)
                .textSelection(.enabled)
                .accessibilityIdentifier("knowledge-text")
            }
        case nil:
            reading
        }
    }

    /// Where a table opens: its top leading corner, or as the launch asks.
    static func anchor(_ launch: KnowledgeLaunch) -> UnitPoint {
        if launch.readsMore { return .bottomLeading }
        return launch.tableScrolled ? .topTrailing : .topLeading
    }

    @ViewBuilder private func foot(inset: Double = Look.Space.xl) -> some View {
        if let read, read.nextLine != nil {
            KnowledgeMoreFoot(reaching: read.reachingMore, failure: read.moreFailure, inset: inset) { read.more() }
        }
    }

    private func delete() {
        guard let file = read?.file, !deleting, let client = hub.reach() else { return }
        deleting = true
        refusal = nil
        Task {
            do throws(SailError) {
                _ = try await client.send(.deleteKnowledge(file.id))
                Haptic.play(.done)
                dismiss()
                hub.deleted(file)
                let name = DiffFacts.split(file.path).name
                toasts?.show(KnowledgeToastWords.deleted(name), action: KnowledgeToastWords.undo) { [hub, toasts] in Self.untrash(file, hub: hub, toasts: toasts) }
            } catch {
                refusal = KnowledgeSaid.words(error)
                Haptic.play(.refused)
            }
            deleting = false
        }
    }
}

extension KnowledgeFileScreen {
    /// Takes `file` back out of the server's trash, the toast's Undo after its delete: the folders that held it hold it again once the
    /// server took it; a refusal is said by the toast that takes the Undo's place, in the server's words.
    static func untrash(_ file: KnowledgeFile, hub: KnowledgeHub, toasts: Toasts?) {
        let name = DiffFacts.split(file.path).name
        guard let client = hub.reach() else {
            toasts?.show(KnowledgeToastWords.notRestored(name, KnowledgeToastWords.signedOut))
            return
        }
        Task {
            do throws(SailError) {
                let restored = try await client.send(try .restoreKnowledgeFromTrash(file.id))
                hub.saved(restored.file)
            } catch {
                toasts?.show(KnowledgeToastWords.notRestored(name, KnowledgeSaid.words(error)))
            }
        }
    }
}

/// What a toast says after an act on a knowledge file whose result is off screen or can be undone.
enum KnowledgeToastWords {
    static let restored = "Restored", rowAdded = "Row added", undo = "Undo"

    /// Said where Undo cannot reach the server at all.
    static let signedOut = "Sail is not connected to the server."

    /// A file put in the trash: "Deleted plan.md".
    static func deleted(_ name: String) -> String {
        "Deleted " + name
    }

    /// A file's Undo the server refused, in its words: "Couldn't restore plan.md. It is gone from the trash."
    static func notRestored(_ name: String, _ words: String) -> String {
        "Couldn’t restore \(name). \(words)"
    }
}

