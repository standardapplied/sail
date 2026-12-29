import SailAPI
import SailDesign
import SailPanels
import SailPhoneChannels
import SailPhoneComputer
import SailPhoneSession
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// A scope's knowledge, or one folder of it (WIRE.md 4zu, 4zw AA3): its folders first, each with how many files it holds where it holds
/// any, then its files, no rules between rows, a lock on what only admins write; read a level at a time, its files a page at a time by
/// the server's cursor, and read again when the stream says something under it changed. Where the server left folders out, one quiet
/// line says so. The bar: Back, the title (Knowledge, or the folder's name) over whose knowledge it is; on the Knowledge page the title
/// opens the card of whose knowledge to show (Company, Mine, each channel, each with its file count where it holds any). At its end one
/// glass group: Search, which turns the bar into the search field, and New, where the person may write here. The page's final shape
/// stands as skeleton rows while it is read; an empty scope says so quietly and offers New file.
struct KnowledgeFolderScreen: View {
    let session: PhoneSession
    let hub: KnowledgeHub
    let prefix: String
    let reach: KnowledgeReach
    let launch: KnowledgeLaunch
    @State private var scope: KnowledgeScope
    @State private var read: KnowledgeFolderRead?
    @State private var menu = false
    @State private var searching = false
    @State private var naming = false
    @State private var launched = false
    @State private var menuShown = false
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, hub: KnowledgeHub, scope: KnowledgeScope, prefix: String, reach: KnowledgeReach, launch: KnowledgeLaunch) {
        self.session = session
        self.hub = hub
        self.prefix = prefix
        self.reach = reach
        self.launch = launch
        _scope = State(initialValue: scope)
    }

    private var isTop: Bool {
        prefix.isEmpty
    }

    private var title: String {
        isTop ? KnowledgeWords.title : String(prefix.dropLast().split(separator: "/").last ?? "")
    }

    private var scopeName: String {
        KnowledgeScopes.name(scope, channels: session.store.me?.channels ?? [])
    }

    var body: some View {
        Group {
            if searching {
                KnowledgeSearchView(session: session, hub: hub, scope: scope, typed: launch.search ?? "") { searching = false }
                    .toolbar(.hidden, for: .navigationBar)
            } else {
                list
                    .toolbar { bar }
            }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .touchMenuCard(isPresented: $menu) { card }
        .sheet(isPresented: $naming) {
            KnowledgeNameSheet(prefix: prefix, admin: reach.admin, typed: launch.newName ?? "", creates: launch.creates) { path in
                naming = false
                shell?.push(.knowledge(.edit(scope, file: nil, path: path)))
            }
        }
        .onAppear(perform: arrive)
        .onDisappear {
            hub.counts.hide()
            menu = false
        }
        .onChange(of: scope) { _, chosen in read = hub.folder(chosen, prefix: prefix) }
        .onChange(of: menu) { _, up in if up { hub.counts.show() } else { hub.counts.hide() } }
        .onChange(of: read?.state == .read) { _, shown in
            guard shown, isTop, launch.menu, !menuShown else { return }
            menuShown = true
            menu = true
        }
        .accessibilityIdentifier("knowledge-page")
    }

    private func arrive() {
        hub.watch(session)
        if read == nil { read = hub.folder(scope, prefix: prefix) }
        guard !launched else { return }
        launched = true
        if isTop, launch.search != nil { searching = true }
        if isTop, launch.newName != nil { naming = true }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        KnowledgeHead(title: title, detail: scopeName, menu: isTop ? { menu = true } : nil)
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { searching = true } label: { BarSymbol.search.image }
                .tip(KnowledgeWords.search)
                .accessibilityLabel(KnowledgeWords.search)
                .accessibilityIdentifier("knowledge-search")
            if reach.makes(in: prefix) {
                Button { naming = true } label: { LineIconView(icon: .plus, size: TouchIcon.barLine) }
                    .tip(KnowledgeWords.newFile)
                    .accessibilityLabel(KnowledgeWords.newFile)
                    .accessibilityIdentifier("knowledge-new")
            }
        }
    }

    private var card: some View {
        let scopes = KnowledgeScopes(channels: session.store.me?.channels ?? [], current: scope, counts: hub.counts.counts)
        let groups = scopes.groups.map { (group: [KnowledgeScopes.Item]) -> [TouchMenuItem] in
            group.map { (item: KnowledgeScopes.Item) -> TouchMenuItem in
                TouchMenuItem(id: item.id, symbol: item.symbol, title: item.title, value: item.value, isCurrent: item.isCurrent)
            }
        }
        return TouchMenuCard(
            title: KnowledgeWords.title, detail: KnowledgeWords.whose, groups: groups, close: { menu = false }, act: { _ in },
            pick: { (id: String) in
                if let chosen = scopes.scope(id) { scope = chosen }
                menu = false
            }
        )
    }

    @ViewBuilder private var list: some View {
        let shown = read
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                switch shown?.state {
                case .read?:
                    rows(shown)
                case let .failed(words)?:
                    KnowledgeLack(title: KnowledgeWords.unread, words: words, action: Said.tryAgain) { shown?.refresh() }
                case .reading?, nil:
                    TouchLoader(Array(repeating: .page(glyph: true), count: 7), waitsOn: "Waiting for the server", said: KnowledgeWords.reading) { arrived = true }
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.s)
                }
            }
            .padding(.top, Look.Space.xs)
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .refreshable { await shown?.reload() }
    }

    @ViewBuilder private func rows(_ shown: KnowledgeFolderRead?) -> some View {
        let entries = shown?.listing.entries ?? []
        if entries.isEmpty, shown?.next == nil {
            KnowledgeLack(
                title: KnowledgeWords.empty, words: KnowledgeWords.emptyNote, action: reach.makes(in: prefix) ? KnowledgeWords.newFile : nil
            ) { naming = true }
            .accessibilityIdentifier("knowledge-empty")
        }
        Group {
            ForEach(entries) { entry in entryRow(entry) }
            if shown?.foldersCut == true {
                PageLine(words: KnowledgeWords.foldersCut).accessibilityIdentifier("knowledge-folders-cut")
            }
        }
        .transition(TouchLoader.arrival(arrived))
        if let shown, shown.next != nil {
            KnowledgeMoreFoot(reaching: shown.reachingMore, failure: shown.moreFailure) { shown.more() }
        }
    }

    @ViewBuilder private func entryRow(_ entry: KnowledgeListing.Entry) -> some View {
        switch entry {
        case let .folder(folder):
            Button { shell?.push(.knowledge(.folder(scope, prefix: folder.id))) } label: {
                PageRow(symbol: .folder, title: folder.name, detail: folder.detail) { trail(locked: folder.locked) }
            }
            .buttonStyle(.row(id: "knowledge-folder-" + folder.name))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("knowledge-folder-" + folder.name)
        case let .file(row):
            Button { shell?.push(.knowledge(.file(scope, id: row.id))) } label: {
                PageRow(symbol: row.symbol, title: row.name, detail: row.detail) { trail(locked: row.locked) }
            }
            .buttonStyle(.row(id: "knowledge-file-" + row.name))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("knowledge-file-" + row.name)
        }
    }

    private func trail(locked: Bool) -> some View {
        HStack(spacing: Look.Space.m) {
            if locked {
                Image(systemName: Symbol.lock.rawValue)
                    .sailSymbol(.xs, weight: .medium)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityLabel("Protected")
            }
            Chevron()
        }
    }
}

/// Knowledge's search, the bar turned into the field (the field is the head, its cross closes the search, the keyboard up as it comes):
/// files whose names or words match, from the server's index, under Files, each with its folder; and lines that hold the words, from
/// the server's grep, under In files, each with its file and line. Both are of the scope shown, read after a pause in typing, one read
/// of each at a time; what the last found stands while the next is read.
struct KnowledgeSearchView: View {
    let session: PhoneSession
    let hub: KnowledgeHub
    let scope: KnowledgeScope
    let close: () -> Void
    @State private var text: String
    @State private var found: Found?
    @State private var reading = false
    /// The skeleton of the first find showed, so what it found fades in.
    @State private var arrived = false
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    /// What one query found.
    struct Found: Equatable {
        let query: String
        let files: [KnowledgeFile]
        let lines: [KnowledgeMatches.Match]
        let failure: String?
    }

    /// The pause in typing before a query is read.
    static let pause = Duration.seconds(Look.Timing.typingPause)

    init(session: PhoneSession, hub: KnowledgeHub, scope: KnowledgeScope, typed: String, close: @escaping () -> Void) {
        self.session = session
        self.hub = hub
        self.scope = scope
        self.close = close
        _text = State(initialValue: typed)
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $text, reading: reading, channel: nil, focused: $focused, submit: {}, everywhere: {}, close: close)
            results.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear { if text.isEmpty { focused = true } }
        .task(id: text) { await search(text) }
        .accessibilityIdentifier("knowledge-search-page")
    }

    @ViewBuilder private var results: some View {
        if let found, found.query.count >= 2 {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let failure = found.failure {
                        PageLine(words: failure, error: true)
                    } else if found.files.isEmpty, found.lines.isEmpty {
                        PageLine(words: KnowledgeWords.nothingFound).accessibilityIdentifier("knowledge-search-none")
                    }
                    if !found.files.isEmpty {
                        SectionHead(title: KnowledgeWords.inNames)
                        ForEach(found.files) { file in fileRow(file) }
                    }
                    if !found.lines.isEmpty {
                        SectionHead(title: KnowledgeWords.inLines)
                        ForEach(Array(found.lines.enumerated()), id: \.offset) { _, match in lineRow(match) }
                    }
                }
                .padding(.bottom, Look.Space.xxl)
            }
            .scrollDismissesKeyboard(.immediately)
            .transition(TouchLoader.arrival(arrived))
        } else if reading {
            TouchLoader(Array(repeating: .page(glyph: true), count: 4), waitsOn: "Waiting for the server", said: KnowledgeWords.reading) { arrived = true }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.s)
                .onAppear { arrived = false }
        }
    }

    private func fileRow(_ file: KnowledgeFile) -> some View {
        let named = DiffFacts.split(file.path)
        return Button { open(file.id, scope: KnowledgeScope(of: file)) } label: {
            PageRow(symbol: KnowledgeKind.symbol(file.path), title: named.name, detail: named.folder.isEmpty ? nil : named.folder) { Chevron() }
        }
        .buttonStyle(.row)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("knowledge-found-" + file.path)
    }

    private func lineRow(_ match: KnowledgeMatches.Match) -> some View {
        Button { open(match.fileID, scope: Self.scope(of: match)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) {
                Image(systemName: KnowledgeKind.symbol(match.path).rawValue)
                    .sailSymbol(.m)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(match.text.trimmingCharacters(in: .whitespaces))
                        .sailMono(.code)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(2)
                    Text(KnowledgeWords.found(match.path, line: match.line))
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.vertical, Look.Space.s)
            .frame(minHeight: Look.Size.rowTwoLine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private static func scope(of match: KnowledgeMatches.Match) -> KnowledgeScope? {
        KnowledgeScope(of: match)
    }

    private func open(_ id: String, scope found: KnowledgeScope?) {
        focused = false
        shell?.push(.knowledge(.file(found ?? scope, id: id)))
    }

    /// Reads what `query` finds after the pause, unless more is typed meanwhile (the task is then cancelled for the next).
    private func search(_ query: String) async {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 2 else {
            found = nil
            return
        }
        try? await Task.sleep(for: Self.pause)
        guard !Task.isCancelled, let client = hub.reach() else { return }
        reading = true
        defer { if !Task.isCancelled { reading = false } }
        let listed: Endpoint<KnowledgePage> = .knowledge(scope, matching: words, limit: 20)
        let grepped: Endpoint<KnowledgeMatches> = .knowledgeLines(holding: words, in: scope, limit: 20)
        async let files = Self.answer(client, listed)
        async let lines = Self.answer(client, grepped)
        let (named, held) = await (files, lines)
        guard !Task.isCancelled else { return }
        let failure = named.failure ?? held.failure
        found = Found(query: words, files: named.value?.files ?? [], lines: held.value?.matches ?? [], failure: failure)
    }

    private static func answer<Response>(_ client: SailClient, _ endpoint: Endpoint<Response>) async -> (value: Response?, failure: String?) {
        do throws(SailError) {
            return (try await client.send(endpoint), nil)
        } catch {
            return (nil, KnowledgeSaid.words(error))
        }
    }
}
