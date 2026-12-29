import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// Search, a tab of its own, or pushed over a channel's page from its bar narrowed to that channel (WIRE.md 4x, 4za, 4zx). On the tab,
/// before anything is typed, the kinds a search narrows to as tiles (``SearchTileGrid``) on the grouped ground with the field at the
/// foot over the tab bar, not focused (owner, 27 Dec); tapped, the keyboard rises with the field on it, the searches the person made
/// before (kept on the device, ``PhoneShellModel/searches``) show in the tiles' place where there are some, and once two characters
/// are typed what the server found takes the page, as they type; emptied, the tiles come back. A tile never leaves Search: it narrows
/// the search to its kind (owner: "like that's a filter"), the field focused and carrying the kind as a chip, and until words are
/// typed the kind's newest as the app holds them stand in the tiles' place (``SearchLatest``); the chip let go, the tiles come back.
/// A channel's search keeps the field as the page's head, with the cross that closes the search at its end and no bar over it,
/// focused as it comes, and the scopes under it, as it has no tiles. All shows a few of each kind and Show all for more, which
/// narrows the search to that kind, a page at a time.
///
/// What it holds and asks is its ``SearchModel``'s, which asks with care (one read at a time, after a pause in typing, never twice
/// for the same query). While a new query is read, what the last one found stays and the field's lens turns to the busy ring, so the
/// page never flashes to empty. A first search with nothing to show yet draws skeleton rows past the design's 150 ms. Nothing found,
/// a failure and a refusal are said in a line, the server's words for the last two.
///
/// A thread or a message opens its thread, pushed; an artifact its preview. A person has nothing to open on the phone yet: their row
/// offers Copy handle. What it found is a snapshot: a row does not follow its thread; the thread opened is read fresh, and says so
/// where it is no longer the person's to see.
///
/// Its state (the search, its words, its filter and the list it holds) belongs to the session it was made from: a sign-out or another
/// company is another session, and the page is made anew for it (``identity(of:)``), never reaching the store of the one before.
public struct SearchScreen: View {
    let session: PhoneSession
    let channel: String?
    let launch: ChannelsLaunch

    init(session: PhoneSession, channel: String?, launch: ChannelsLaunch) {
        self.session = session
        self.channel = channel
        self.launch = launch
    }

    public var body: some View {
        SearchPage(session: session, channel: channel, launch: launch)
            .id(Self.identity(of: session))
    }

    /// What the page's state is kept for: the session itself, so another session makes another page.
    static func identity(of session: PhoneSession) -> ObjectIdentifier {
        ObjectIdentifier(session)
    }

    /// Whether `text` is asked of the server: two characters and more once trimmed, as ``SearchModel`` asks; past its most, only
    /// while what the last words found is `shown` (it stays, under the line that says the words are too long).
    static func asks(_ text: String, shown: Bool) -> Bool {
        let length = SearchModel.query(text).unicodeScalars.count
        return length >= SearchModel.least && (length <= SearchModel.most || shown)
    }
}

/// The page ``SearchScreen`` draws for one session.
private struct SearchPage: View {
    let session: PhoneSession
    let channel: String?
    let launch: ChannelsLaunch
    @State private var model: SearchModel
    @State private var text = ""
    @State private var launched = false
    @State private var linesCache = SearchLinesCache()
    /// The store's list a filter holds while it shows (``SearchLatest/list(_:)``), taken as it is chosen and given back as it goes.
    @State private var latestHold: PairedHold<String>?
    /// The company's people a People filter shows before words, made as it is chosen and again only as the members it reads change.
    @State private var people: [SearchLines.Person] = []
    /// A channel's field's focus (SwiftUI's own field), and the Search tab's (its UIKit field's, ``SearchWordsField``).
    @FocusState private var focused: Bool
    @State private var typing = false
    /// The loader of a search, and of the company's artifacts, showed: what takes its place fades in.
    @State private var arrived = false
    @State private var latestArrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss
    @Environment(\.rootHasMenu) private var rootHasMenu

    /// The search of `session`, narrowed to channel `channel` where one is given (its id).
    public init(session: PhoneSession, channel: String? = nil, launch: ChannelsLaunch = ChannelsLaunch()) {
        self.session = session
        self.channel = channel
        self.launch = launch
        let store = session.store
        _model = State(initialValue: SearchModel(channel: channel, reach: { [weak store] in store?.searcher }))
    }

    var body: some View {
        page
            .onChange(of: text) { _, typed in model.type(typed) }
            .onChange(of: model.shown?.key) { _, key in typeNext(after: key) }
            .onChange(of: model.scope) { _, scope in hold(for: scope) }
            .onAppear(perform: arrive)
            .onDisappear { latestHold?.disappear() }
            .accessibilityIdentifier("search-screen")
    }

    /// The Search tab: the tiles, a filter's newest or what was found, and the field at the foot carrying the filter, over the tab
    /// bar and riding on the keyboard; the menu's bar over it as on every tab's root, and no bar where the root has no menu (a
    /// regular width's side column standing beside it), so no empty band stands over the tiles. A channel's search: the field as the page's
    /// head with the cross that goes back, the scopes, then what was found, with no bar.
    @ViewBuilder private var page: some View {
        if channel == nil {
            let shows = shows
            VStack(spacing: 0) {
                tooLong
                content(shows)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SearchFootField(
                    text: $text, filter: model.scope, reading: model.reading, focused: $typing, submit: submit, unfilter: unfilter, close: close
                )
                .toastFloor()
            }
            .background(Color(look.ground).ignoresSafeArea())
            .easesSteps(on: shows)
            .navigationTitle(SearchWords.title)
            .toolbar(rootHasMenu ? .automatic : .hidden, for: .navigationBar)
        } else {
            VStack(spacing: 0) {
                SearchField(
                    text: $text, reading: model.reading, channel: channelName, focused: $focused, submit: submit,
                    everywhere: { model.everywhere() }, close: close
                )
                scopes
                content(shows)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .background(Color(look.ground).ignoresSafeArea())
            .barTitle(SearchWords.title)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    /// What the page shows now (``SearchShows``), from the field's own words, so emptying them brings the tiles back in the same
    /// frame, never a frame of what the last words found.
    private var shows: SearchShows {
        let tiles = channel == nil
        return SearchShows(
            focused: isFocused, searches: !(shell?.searches ?? []).isEmpty, asks: SearchScreen.asks(text, shown: model.shown != nil), tiles: tiles,
            filtered: tiles && model.scope != .all
        )
    }

    /// Whether the field is focused: the channel's, or the tab's.
    private var isFocused: Bool {
        channel == nil ? typing : focused
    }

    private func focus(_ on: Bool) {
        if channel == nil { typing = on } else { focused = on }
    }

    /// The words' length said where it is too long, and the scopes.
    @ViewBuilder private var scopes: some View {
        tooLong
        SearchScopes(chosen: model.scope) { model.choose($0) }
            .padding(.vertical, Look.Space.xs)
    }

    /// The words' length, said where it is too long.
    @ViewBuilder private var tooLong: some View {
        if model.tooLong {
            Text(SearchWords.tooLong)
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .padding(.horizontal, Look.Space.xl)
                .padding(.bottom, Look.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("search-too-long")
        }
    }

    /// The channel the search is narrowed to, by name, while it is.
    private var channelName: String? {
        model.channel.flatMap { id in session.store.me?.channels.first { $0.id == id }?.name }
    }

    /// A channel's search comes with its keyboard up as it is pushed; the Search tab's does not: its tiles show until its field is
    /// tapped. Coming Back from what a result opened leaves the keyboard down and the list where it was, its words still there.
    private func arrive() {
        let filtered = channel == nil && launch.searchScope != nil
        if text.isEmpty, channel != nil || (!launched && (launch.searchFocused || filtered)) { focus(true) }
        hold(for: model.scope)
        latestHold?.appear()
        guard !launched else { return }
        launched = true
        for query in launch.searchRecents.reversed() { shell?.remember(search: query) }
        if let scope = launch.searchScope.flatMap(SearchModel.Scope.init(rawValue:)) { model.choose(scope) }
        if let query = launch.search {
            text = query
            model.type(query)
            model.submit()
        }
    }

    /// The launch's second query, typed once the first has landed: a frame of a search read over what the last one found.
    private func typeNext(after key: SearchModel.Key?) {
        guard let next = launch.searchNext, key?.query == launch.search, text != next else { return }
        text = next
    }

    /// The cross: a channel's search goes back to its channel; the Search tab's is emptied, its filter let go and its keyboard put
    /// away, its tiles back.
    private func close() {
        focus(false)
        guard channel == nil else { return dismiss() }
        text = ""
        model.choose(.all)
    }

    /// A tile: the search narrowed to its kind, the field focused with the keyboard up. Artifacts' list that failed is asked again.
    private func filter(_ kind: SearchModel.Scope) {
        model.choose(kind)
        focus(true)
        if let list = SearchLatest.list(kind), session.store.failed[.artifacts(list)] != nil { session.store.retry(.artifacts(list)) }
    }

    /// The chip let go (its cross, or a backspace with no words): the search is of everything again, the keyboard kept up; with no
    /// words the tiles come back.
    private func unfilter() {
        model.choose(.all)
        focus(true)
    }

    /// The store's list the Search tab's filter `scope` holds while it shows: taken as it is chosen, given back as it goes.
    private func hold(for scope: SearchModel.Scope) {
        guard channel == nil else { return }
        let store = session.store
        let made = latestHold ?? PairedHold<String>(take: { store.list(artifactsOf: $0) }, give: { store.unlist(artifactsOf: $0) })
        latestHold = made
        made.want(SearchLatest.list(scope))
    }

    private func submit() {
        model.submit()
        remember()
    }

    /// The query is kept as one of the person's searches: on Return, and as they open something it found.
    private func remember() {
        if model.asks { shell?.remember(search: model.query) }
    }

    // MARK: What the page shows

    @ViewBuilder
    private func content(_ shows: SearchShows) -> some View {
        if shows == .tiles {
            ScrollView {
                SearchTileGrid(choose: filter)
                    .padding(.bottom, Look.Space.l)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.immediately)
        } else if shows == .before {
            before
        } else if shows == .latest {
            latest
        } else if let failure = model.failure {
            failed(failure).transition(TouchLoader.arrival(arrived))
        } else if let shown = model.shown {
            found(shown).transition(TouchLoader.arrival(arrived))
        } else {
            TouchLoader(Array(repeating: .page(glyph: true), count: 4), waitsOn: SearchWords.waiting, said: SearchWords.searching) { arrived = true }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.s)
                .onAppear { arrived = false }
        }
    }

    /// Before two characters: the searches made before, or the one hint of what it finds.
    @ViewBuilder
    private var before: some View {
        let searches = shell?.searches ?? []
        if searches.isEmpty {
            HomeMessage(title: SearchWords.hintTitle, words: SearchWords.hint, action: nil) {}
                .accessibilityElement(children: .combine)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    SearchRecentHead { shell?.forgetSearches() }
                    ForEach(searches, id: \.self) { query in
                        SearchRecentRow(query: query) {
                            text = query
                            model.type(query)
                            submit()
                        }
                    }
                }
                .padding(.bottom, Look.Space.xxl)
            }
            .scrollDismissesKeyboard(.immediately)
        }
    }

    /// A filter's newest before words, as the app holds them (``SearchLatest``), in the rows its results draw; nothing where it holds
    /// none, or for a kind it cannot say the newest of. The company's artifacts draw skeleton rows while their first page is read.
    @ViewBuilder
    private var latest: some View {
        switch model.scope {
        case .threads:
            Watching(session, [.threads, .thread, .running]) { store in
                let now = Date()
                let lines = SearchLatest.threads(shell?.recents ?? []) { id in
                    store.held(thread: id).map { held in SearchLines.Held(facts: store.row(of: held, now: now), restricted: held.visibility == .known(.restricted)) }
                }
                latestList(.threads, shown: !lines.isEmpty) { ForEach(lines) { thread($0) } }
            }
        case .people:
            Watching(session, [.threads, .me]) { store in
                latestList(.people, shown: !people.isEmpty) { ForEach(people) { person($0) } }
                    .onChange(of: SearchPeopleKey(members: store.members, me: store.me?.person.id), initial: true) { _, key in
                        people = SearchLatest.people(key.members, me: key.me)
                    }
            }
        case .artifacts:
            Watching(session, [.artifacts]) { store in
                let screen = store.artifactsScreen(thread: SessionStore.everyArtifact)
                if let rows = screen.rows {
                    latestList(.artifacts, shown: !rows.isEmpty) { ForEach(rows) { artifact($0) } }
                        .transition(TouchLoader.arrival(latestArrived))
                } else if let error = screen.failed {
                    let list = SessionStore.everyArtifact
                    ArtifactLack(title: ArtifactWords.cannotList, words: error.description, again: error.mayTryAgain ? { store.retry(.artifacts(list)) } : nil)
                        .accessibilityIdentifier("search-artifacts-failed")
                        .transition(TouchLoader.arrival(latestArrived))
                } else {
                    TouchLoader(Array(repeating: .page(glyph: true), count: 4), waitsOn: SearchWords.waiting, said: SearchWords.loadingArtifacts) { latestArrived = true }
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.s)
                }
            }
        case .all, .messages, .knowledge:
            Color.clear
        }
    }

    /// A filter's newest under their head, where there are any.
    @ViewBuilder
    private func latestList(_ kind: SearchModel.Scope, shown: Bool, @ViewBuilder rows: () -> some View) -> some View {
        if shown {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ChannelGroupHead(title: SearchWords.latest(kind), count: nil).equatable()
                    rows()
                }
                .padding(.bottom, Look.Space.xxl)
            }
            .scrollDismissesKeyboard(.immediately)
        } else {
            Color.clear
        }
    }

    /// A failure in the server's words: Try again where asking again may mend it; a refusal of the query or of the channel, the way
    /// out of it instead.
    private func failed(_ failure: SailError) -> some View {
        let refused = failure.refusesTheAsk
        let narrowed = model.channel != nil && failure.refusal == .known(.notFound)
        let action = narrowed ? SearchWords.everywhere : (failure.mayTryAgain && !refused ? Said.tryAgain : nil)
        return HomeMessage(title: refused || narrowed ? SearchWords.refused : SearchWords.cannotSearch, words: failure.description, action: action) {
            if narrowed { model.everywhere() } else { model.retry() }
        }
        .accessibilityIdentifier("search-failed")
    }

    @ViewBuilder
    private func found(_ shown: SearchModel.Results) -> some View {
        if shown.isEmpty {
            nothing(shown.key)
        } else {
            let drawn = lines(of: shown)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if shown.key.scope == .all { all(drawn, shown) } else { scoped(drawn, shown) }
                }
                .padding(.bottom, Look.Space.xxl)
            }
            .scrollDismissesKeyboard(.immediately)
            .id(shown.key)
        }
    }

    /// Nothing found: the query in quotes and, where the search was narrowed, what it looked through and the way to look everywhere.
    private func nothing(_ key: SearchModel.Key) -> some View {
        let name = key.channel.flatMap { id in session.store.me?.channels.first { $0.id == id }?.name }
        let narrowed = SearchWords.narrowed(scope: key.scope, channel: name)
        return HomeMessage(
            title: SearchWords.none(Shown(key.query).text), words: narrowed ?? "", action: narrowed == nil ? nil : (key.channel != nil ? SearchWords.everywhere : SearchWords.allKinds)
        ) {
            if key.channel != nil { model.everywhere() } else { model.choose(.all) }
        }
        .accessibilityIdentifier("search-none")
    }

    /// All: each kind with something found, a few rows, its count where all of it is read, and Show all where there is more.
    @ViewBuilder
    private func all(_ lines: SearchLines, _ shown: SearchModel.Results) -> some View {
        section(.threads, shown) { ForEach(lines.threads.prefix(Self.few)) { thread($0) } }
        section(.messages, shown) { ForEach(lines.messages.prefix(Self.few)) { message($0) } }
        section(.people, shown) { ForEach(lines.people.prefix(Self.few)) { person($0) } }
        section(.knowledge, shown) { ForEach(lines.knowledge.prefix(Self.few)) { knowledge($0) } }
    }

    /// How many rows of each kind All shows.
    static let few = SearchModel.allLimit - 1

    @ViewBuilder
    private func section(_ kind: SearchModel.Scope, _ shown: SearchModel.Results, @ViewBuilder rows: () -> some View) -> some View {
        let count = shown.count(kind)
        if count > 0 {
            let whole = shown.whole(kind)
            ChannelGroupHead(title: SearchWords.name(kind), count: shown.counted(kind)).equatable()
            rows()
            if !whole || count > Self.few {
                HomeShowAllRow(words: SearchWords.showAll(kind)) { model.choose(kind) }
                    .accessibilityIdentifier("search-show-all-" + kind.rawValue)
            }
        }
    }

    /// One scope: its rows, read on a page at a time as the end comes into sight.
    @ViewBuilder
    private func scoped(_ lines: SearchLines, _ shown: SearchModel.Results) -> some View {
        let kind = shown.key.scope
        ChannelGroupHead(title: SearchWords.name(kind), count: shown.counted(kind)).equatable()
        switch kind {
        case .threads: ForEach(lines.threads) { thread($0) }
        case .messages: ForEach(lines.messages) { message($0) }
        case .people: ForEach(lines.people) { person($0) }
        case .artifacts: ForEach(lines.artifacts) { artifact($0) }
        case .knowledge: ForEach(lines.knowledge) { knowledge($0) }
        case .all: EmptyView()
        }
        if case .failed = model.paging {
            HomeFailedRow(words: SearchWords.moreFailed, action: Said.tryAgain) { model.retry() }
        } else if let next = shown.next, model.current {
            TouchSkeletonRows([.page(glyph: true), .page(glyph: true)])
                .padding(.horizontal, Look.Space.xl)
                .task(id: next) { model.more() }
        }
    }

    // MARK: Rows

    private func thread(_ line: SearchLines.Thread) -> some View {
        Button { open(.thread(line.id)) } label: { SearchThreadRow(line: line).equatable() }
            .buttonStyle(.row(id: "search-thread-" + line.id))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("search-thread-" + line.id)
    }

    private func message(_ line: SearchLines.Message) -> some View {
        Button { open(.thread(line.thread)) } label: { SearchMessageRow(line: line).equatable() }
            .buttonStyle(.row(id: "search-message-" + line.id))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("search-message-" + line.id)
    }

    private func person(_ line: SearchLines.Person) -> some View {
        SearchPersonRow(line: line).equatable()
            .contextMenu {
                Button(SearchWords.copyHandle, systemImage: Symbol.person.rawValue) { UIPasteboard.general.string = line.handle.text }
            }
            .accessibilityIdentifier("search-person-" + line.id)
    }

    private func artifact(_ row: ArtifactRow) -> some View {
        Button { open(.artifact(row.id)) } label: { ArtifactListRow(row: row).equatable() }
            .buttonStyle(.row(id: "search-artifact-" + row.id))
            .accessibilityIdentifier("search-artifact-" + row.id)
    }

    private func knowledge(_ line: SearchLines.Knowledge) -> some View {
        Button { open(.knowledge(.file(line.scope, id: line.id))) } label: { SearchKnowledgeRow(line: line).equatable() }
            .buttonStyle(.row(id: "search-knowledge-" + line.id))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("search-knowledge-" + line.id)
    }

    private func open(_ destination: PhoneDestination) {
        remember()
        shell?.push(destination)
    }

    /// The lines of `shown`, made once for each set of results (``SearchLinesCache``).
    private func lines(of shown: SearchModel.Results) -> SearchLines {
        let store = session.store
        let now = Date()
        return linesCache.lines(for: shown) { results in
            SearchLines(
                results, now: now, me: store.me.map { ($0.person.id, $0.person.name) }, member: member,
                facts: { id in store.held(thread: id).map { store.row(of: $0, now: now) } }, artifact: { store.row(of: $0) }
            )
        }
    }

    /// Member `id` of channel `channel`, as the store holds the channel's members; nil where it holds none.
    private func member(_ id: String, _ channel: String) -> Member? {
        session.store.members[channel]?.first { $0.id == id }
    }
}

/// What a People filter's list is made from: the members the store holds and who the person is. The list is made again only when
/// this changes, never on another redraw.
struct SearchPeopleKey: Equatable {
    let members: [String: [Member]]
    let me: String?
}

extension SailError {
    /// The refusal's code, where it is the server's refusal.
    var refusal: Open<ErrorCode>? {
        if case let .refused(refused) = self { refused.code } else { nil }
    }

    /// Whether the server refused the query itself (too long, a character it does not take): asking again as it is cannot mend it.
    var refusesTheAsk: Bool {
        [.known(.invalidRequest), .known(.badRequest)].contains(refusal)
    }
}
