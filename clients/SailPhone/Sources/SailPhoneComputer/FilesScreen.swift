import SailAPI
import SailDesign
import SailFiles
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTerminalWire
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A thread's files, pushed from its sandbox's page (WIRE.md 4k): at the sandbox's folder, Find, which the server answers (4zr W5);
/// then Changed, what differs from `HEAD`, the first few with Show all, each opening what changed in it; then the folder's entries,
/// folders first. A folder pushes a page of its own, one level at a time, and a file opens in the reader. Read-only. Every page of the thread's files shares one visit (``ThreadFilesHub``): opened as
/// the first shows, closed as the last goes.
///
/// Offered only while the sandbox runs: while it does not, the page says its state, with Start; nothing is asked of a sandbox that
/// does not run, and while it starts Sail's mark draws alone over the one line saying so. Skeleton rows of the list's shape while it
/// connects; one quiet line, with Try again, for a connection lost; a refusal in the host's or the server's words.
struct FilesScreen: View {
    private static let kinds: SessionStore.Changed = [.thread, .threads, .children, .computers, .me, .connection]
    /// How many changed files show before Show all.
    static let changedShown = 5

    let session: PhoneSession
    let thread: String
    /// The folder shown, nil for the sandbox's own.
    let folder: FileName?
    let hub: ThreadFilesHub
    @State private var visit: ThreadFilesVisit?
    @State private var typed: String
    @State private var found: Found?
    @State private var showsAll = false
    /// Its folder is listed for it: shown to the visit, and not yet let go.
    @State private var listed = false
    @State private var arrived = false
    @FocusState private var finding: Bool
    @Environment(\.look) private var look
    @Environment(\.threadIsOnTop) private var onTop
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, thread: String, folder: FileName?, hub: ThreadFilesHub, find: String? = nil) {
        self.session = session
        self.thread = thread
        self.folder = folder
        self.hub = hub
        _typed = State(initialValue: find ?? "")
    }

    var body: some View {
        let _ = session.watch(Self.kinds)
        let store = session.store
        let held = store.held(thread: thread)
        let computer = held?.computer
        let runs = computer?.state == .known(.running) && held?.owner == store.me?.person.id
        let starts = held.map { $0.owner == store.me?.person.id && NotRunning.starts($0.computer, facts: store.computerFacts(of: thread)) } ?? false
        ZStack {
            if starts {
                TouchMarkLoader(ThreadWords.startingSandbox, waitsOn: FilesWords.waitingOn)
                    .accessibilityIdentifier("files-starting")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let held, held.owner != store.me?.person.id {
                            PageLine(words: FilesWords.notOwner)
                        } else if let held, !runs {
                            NotRunning(session: session, thread: thread, computer: held.computer)
                        } else if let visit {
                            shown(visit)
                        } else {
                            loading
                        }
                    }
                    .padding(.bottom, Look.Space.xxl)
                }
                .scrollDismissesKeyboard(.immediately)
                .refreshable { await visit?.changesRefreshed() }
            }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .pageHead(title, thread: subtitle(held))
        .onChange(of: runs, initial: true) { _, runs in
            if runs { take() }
        }
        .onAppear { if runs { take() } }
        .onChange(of: computer) { _, computer in visit?.told(computer) }
        // Opened where the store holds no such thread (a launch straight to this page): the thread under it would have.
        .onChange(of: onTop, initial: true) { _, top in
            if top, session.store.held(thread: thread) == nil { session.store.open(thread: thread) }
        }
        .onDisappear {
            // A page covered by one pushed over it is still in the path: its folder stays listed for the way back.
            let page = PhoneDestination.threadFiles(thread: thread, folder: folder?.key)
            if let visit, let folder, shell?.holds(page) != true {
                visit.hide(folder: folder)
                listed = false
            }
            hub.leave(thread)
        }
        .accessibilityIdentifier(folder == nil ? "files-page" : "folder-page")
    }

    private var title: String {
        folder.map { $0.leaf.shown } ?? FilesWords.title
    }

    /// Under the title: the thread's title at the sandbox's folder, the folder's path under it on a folder's page.
    private func subtitle(_ held: ChannelThread?) -> String? {
        guard let folder else { return held.map { ThreadWords.title($0.title) } }
        let root = FileName(FileTree.workspaceHome + "/workspace")
        guard let holder = folder.holder, holder.isUnder(root) else { return FilesWords.title }
        return String(decoding: holder.bytes.dropFirst(root.slashed.count), as: UTF8.self)
    }

    /// The thread's visit, taken as the page first shows while the sandbox runs, and its folder listed.
    private func take() {
        let taken = visit ?? hub.visit(thread)
        visit = taken
        guard let folder, !listed else { return }
        listed = true
        taken.show(folder: folder)
    }

    private var loading: some View {
        TouchLoader(Array(repeating: .list(level: 0, glyph: true), count: 5), waitsOn: FilesWords.waitingOn, said: FilesWords.reading) { arrived = true }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.l)
    }

    @ViewBuilder
    private func shown(_ visit: ThreadFilesVisit) -> some View {
        let at = folder ?? visit.root
        if folder == nil {
            FindField(text: $typed, focused: $finding)
                .task(id: typed) { await find(typed, in: visit) }
        }
        ConnectionLine(connection: visit.connection) { visit.tryAgain() }
        if Self.refused(visit.connection) {
            EmptyView()
        } else if Self.finds(typed) {
            FoundRows(found: found) { open($0, folder: false) }
        } else {
            Group {
                if folder == nil { changed(visit) }
                entries(visit, at: at)
            }
            .opacity(Self.dims(visit.connection) ? Look.dim : 1)
        }
    }

    /// Whether the typed words ask a find: any but spaces. Its answer, or its wait, then stands in the folder's place.
    static func finds(_ typed: String) -> Bool {
        !typed.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func refused(_ connection: ThreadFilesVisit.Connection) -> Bool {
        if case .refused = connection { true } else { false }
    }

    private static func dims(_ connection: ThreadFilesVisit.Connection) -> Bool {
        if case .reconnecting = connection { true } else { false }
    }

    @ViewBuilder
    private func changed(_ visit: ThreadFilesVisit) -> some View {
        switch visit.changes {
        case .reading:
            if visit.connection == .open || visit.connection == .opening {
                SectionHead(title: FilesWords.changed)
                TouchSkeletonRows([.twoLine, .twoLine])
                    .padding(.horizontal, Look.Space.xl)
            }
        case let .failed(words):
            SectionHead(title: FilesWords.changed)
            PageLine(words: words, error: true)
        case let .listed(files, cut, failures):
            if !files.isEmpty || !failures.isEmpty {
                SectionHead(title: FilesWords.changed, count: files.count)
                let shown = showsAll ? files : Array(files.prefix(Self.changedShown))
                ForEach(shown) { file in
                    ChangedRow(file: file, opens: ChangedRow.opens(file, under: visit.root)) { openChanged(file, under: visit.root) }
                }
                if !showsAll, files.count > Self.changedShown {
                    ShowAll(count: files.count) { showsAll = true }
                }
                if cut { PageLine(words: FilesWords.changedCut) }
                ForEach(failures, id: \.self) { PageLine(words: $0, error: true) }
            }
        }
    }

    @ViewBuilder
    private func entries(_ visit: ThreadFilesVisit, at path: FileName) -> some View {
        let shows = visit.items(in: path) != nil || visit.refusal(of: path) != nil || visit.connection == .open || visit.connection == .opening
        if folder == nil, shows { SectionHead(title: FilesWords.all) }
        if let refusal = visit.refusal(of: path) {
            PageLine(words: refusal, error: true)
        } else if let items = visit.items(in: path) {
            if items.isEmpty {
                PageLine(words: FilesWords.empty).padding(.top, folder == nil ? 0 : Look.Space.l)
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    EntryRow(item: item) { open(item.path, folder: item.kind == .folder) }
                        .transition(TouchLoader.arrival(arrived))
                }
            }
            .padding(.top, folder == nil ? 0 : Look.Space.s)
            if visit.cut(path) { PageLine(words: FileTree.truncatedNote(items.count)) }
        } else if visit.connection == .open || visit.connection == .opening {
            TouchLoader(Array(repeating: .list(level: 0, glyph: true), count: 5), waitsOn: FilesWords.waitingOn, said: FilesWords.reading) { arrived = true }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, folder == nil ? 0 : Look.Space.l)
        }
    }

    private func open(_ path: FileName, folder isFolder: Bool) {
        finding = false
        if isFolder {
            shell?.push(.threadFiles(thread: thread, folder: path.key))
        } else {
            shell?.push(.threadFile(thread: thread, path: path.key))
        }
    }

    /// A changed file opens what changed in it, where it is under the sandbox's folder; one outside it, the reader.
    private func openChanged(_ file: ChangedFile, under root: FileName) {
        if let relative = ChangedRow.relative(file, under: root) {
            shell?.push(.threadDiff(thread: thread, path: relative, base: nil))
        } else {
            shell?.push(.threadFile(thread: thread, path: file.path.key))
        }
    }

    /// Finds what the typed words name, a moment after the last key (a new key cancels the wait and the find under way): the server's
    /// files, or its refusal in its words.
    private func find(_ words: String, in visit: ThreadFilesVisit) async {
        guard Self.finds(words) else {
            found = nil
            return
        }
        try? await Task.sleep(for: .seconds(Look.Timing.typingPause))
        guard !Task.isCancelled else { return }
        let answer: Found
        do throws(SailError) {
            answer = .files(try await visit.find(words, cap: FilesWords.findCap))
        } catch {
            answer = .refused(ThreadFilesVisit.words(failing: error))
        }
        guard !Task.isCancelled else { return }
        found = answer
    }
}

/// What Find answered: the files it found, or why it could not.
enum Found: Equatable {
    case files(FoundFiles)
    case refused(String)
}

/// A changed file: its name over the folder holding it (cut from its head, so its nearest folder stays), and the mark of how it
/// changed at its end in the mono face. It opens what changed in it; a deleted file outside the sandbox's folder opens nothing.
struct ChangedRow: View {
    let file: ChangedFile
    let opens: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            PageRow(symbol: .document, title: file.name, detail: file.folder.isEmpty ? nil : file.folder, dimmed: !opens) {
                ChangeMark(mark: file.mark)
            }
        }
        .buttonStyle(.row)
        .disabled(!opens)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([file.name, file.said, file.folder].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(opens ? .isButton : [])
        .accessibilityIdentifier("files-changed-row")
    }

    /// Its path under the sandbox's folder `root`, as a diff asks it; none for a file outside it.
    static func relative(_ file: ChangedFile, under root: FileName) -> String? {
        guard file.path.isUnder(root) else { return nil }
        return String(validating: file.path.bytes.dropFirst(root.slashed.count), as: UTF8.self)
    }

    /// Whether it opens anything: what changed in it, under the sandbox's folder; else the reader, while it is there to read.
    static func opens(_ file: ChangedFile, under root: FileName) -> Bool {
        relative(file, under: root) != nil || file.opens
    }
}

/// How a file changed, one letter in the mono face, quiet.
struct ChangeMark: View {
    let mark: String
    @Environment(\.look) private var look

    var body: some View {
        Text(mark)
            .sailMono(.code.weighted(.semibold))
            .foregroundStyle(Color(look.textTertiary))
            .frame(minWidth: PageMeasure.glyph)
            .accessibilityHidden(true)
    }
}

/// An entry of a folder: a folder with its chevron, a file, a link that leads nowhere dimmed.
private struct EntryRow: View, Equatable {
    let item: FileItem
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            PageRow(symbol: item.kind == .folder ? .folder : .document, title: item.name, dimmed: item.kind == .brokenLink || item.kind == .other) {
                if item.kind == .folder { Chevron() }
            }
        }
        .buttonStyle(.row)
        .disabled(item.kind == .brokenLink || item.kind == .other)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.kind == .folder ? "\(item.name), folder" : item.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(item.kind == .folder ? "files-folder-row" : "files-file-row")
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item
    }
}

/// What Find found: each file's name over the folder holding it, and a line where more matched than the server lists; that nothing
/// was; or the server's refusal in its words. Skeleton rows of their shape while the first find is on its way, its answer fading in
/// where they showed; a later find keeps the last answer until its own comes.
private struct FoundRows: View {
    let found: Found?
    let open: (FileName) -> Void
    @State private var arrived = false

    var body: some View {
        if let found {
            Group { rows(found) }.transition(TouchLoader.arrival(arrived))
        } else {
            TouchLoader([.twoLine, .twoLine, .twoLine], waitsOn: FilesWords.waitingOn, said: FilesWords.finding) { arrived = true }
                .padding(.horizontal, Look.Space.xl)
        }
    }

    @ViewBuilder
    private func rows(_ found: Found) -> some View {
        switch found {
        case let .refused(words):
            PageLine(words: words, error: true).accessibilityIdentifier("files-find-refused")
        case let .files(answer) where answer.files.isEmpty:
            PageLine(words: FilesWords.nothingFound)
        case let .files(answer):
            SectionHead(title: FilesWords.found, count: answer.files.count)
            ForEach(answer.files) { file in
                Button { open(file.path) } label: {
                    PageRow(symbol: .document, title: file.name, detail: file.folder.isEmpty ? nil : file.folder) { EmptyView() }
                }
                .buttonStyle(.row)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("files-found-row")
            }
            if answer.more { PageLine(words: FilesWords.foundMore) }
        }
    }
}

/// Show all, at the foot of a capped list: the words and how many, quiet, the whole row the target, under the rows' titles.
private struct ShowAll: View {
    let count: Int
    let press: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: press) {
            Text(FilesWords.showAll(count))
                .sailText(.label)
                .foregroundStyle(Color(look.textSecondary))
                .padding(.leading, Look.Space.xl + PageMeasure.glyph + Look.Space.m)
                .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.row)
        .accessibilityIdentifier("files-show-all")
    }
}

/// The connection's one quiet line where it is not open: reconnecting, lost with Try again, or refused in its words. Nothing while it
/// opens (the skeleton says that) or is open.
private struct ConnectionLine: View {
    let connection: ThreadFilesVisit.Connection
    let again: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        switch connection {
        case .opening, .open: EmptyView()
        case .reconnecting: PageLine(words: FilesWords.reconnecting)
        case let .lost(why), let .stopped(why):
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                Text(why).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: again) {
                    Text(Said.tryAgain)
                        .sailText(.small.weighted(.semibold))
                        .foregroundStyle(Color(look.text))
                        .touchTarget()
                }
                .buttonStyle(.dim)
                .accessibilityIdentifier("files-try-again")
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.s)
        case let .refused(words): PageLine(words: words, error: true).accessibilityIdentifier("files-refused")
        }
    }
}

/// Find: the lens, the words, and a clear button while there are any; a bar high, a box's corners, on the well.
private struct FindField: View {
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var height = Look.Size.bar

    var body: some View {
        HStack(spacing: Look.Space.s) {
            Image(systemName: Symbol.lens.rawValue)
                .sailSymbol(.s, weight: .medium)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            TextField(FilesWords.find, text: $text)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .focused(focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("files-find")
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .sailSymbol(.m)
                        .foregroundStyle(Color(look.textTertiary))
                        .frame(width: Look.Size.bar, height: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dim)
                .tip(FilesWords.clear)
                .accessibilityLabel(FilesWords.clear)
            }
        }
        .padding(.leading, Look.Space.m)
        .padding(.trailing, text.isEmpty ? Look.Space.m : 0)
        .frame(minHeight: height)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .padding(.horizontal, Look.Space.l)
        .padding(.top, Look.Space.xs)
    }
}

/// A thread's Files while its sandbox does not run: its state in the words its Terminal and Files say it (``ThreadWords``), with
/// Start, busy while the start is on its way; its failure's reason, with Try again. Nothing is asked of a sandbox that does not run.
/// While it starts and nothing was refused the page shows none of this: the mark is its loader (``starts(_:facts:)``).
struct NotRunning: View {
    let session: PhoneSession
    let thread: String
    let computer: ChannelThread.Computer
    @Environment(\.look) private var look

    var body: some View {
        let facts = session.store.computerFacts(of: thread)
        let starting = facts?.start == .underWay || computer.state == .known(.starting)
        let words = Self.words(computer.state, facts: facts)
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(words.title).sailText(.panelTitle).foregroundStyle(Color(look.text))
            Text(words.body).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            if let refused = Self.refused(facts?.start) {
                Text(refused).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
            }
            Button { session.store.startComputer(thread: thread) } label: {
                BusyLabel(words.verb, busy: starting, saying: ThreadWords.startingWord).frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(kind: .primary, look: look))
            .disabled(starting)
            .padding(.top, Look.Space.m)
            .accessibilityIdentifier("files-start")
        }
        .padding(PageMeasure.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .padding(.horizontal, PageMeasure.cardInset)
        .padding(.top, Look.Space.s)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files-not-running")
    }

    /// Whether the sandbox is starting with nothing to say but that: the whole page then waits on it, under Sail's mark.
    static func starts(_ computer: ChannelThread.Computer, facts: ThreadComputerFacts?) -> Bool {
        (facts?.start == .underWay || computer.state == .known(.starting)) && refused(facts?.start) == nil
    }

    private static func words(_ state: Open<ChannelThread.Computer.State>, facts: ThreadComputerFacts?) -> (title: String, body: String, verb: String) {
        switch state {
        case .known(.starting): return (ThreadWords.startingSandbox, ThreadWords.startingSandboxBody, ThreadWords.startSandbox)
        case .known(.stopped): return (ThreadWords.sandboxStopped, ThreadWords.sandboxStoppedBody, ThreadWords.startSandbox)
        case .known(.failed):
            var reason = SandboxPageWords.failedBody
            if case let .failed(said?)? = facts?.state { reason = said }
            return (ThreadWords.couldNotStart, reason, Said.tryAgain)
        default: return (ThreadWords.noSandbox, ThreadWords.noSandboxBody, ThreadWords.startSandbox)
        }
    }

    private static func refused(_ start: CommandOutcome?) -> String? {
        switch start {
        case let .refused(words)?: words
        case .unconfirmed?: ThreadWords.notKnownStartedSandbox
        default: nil
        }
    }
}

/// The words of a thread's files' pages, each once.
enum FilesWords {
    static let title = "Files", changed = "Changed", all = "All files", found = "Found"
    static let find = "Find a file", clear = "Clear", nothingFound = "No file of that name found."
    static let reading = "Reading this thread’s files", finding = "Finding files", waitingOn = "Waiting for this thread’s sandbox"
    static let reconnecting = "Reconnecting to this thread’s sandbox"
    static let empty = "This folder is empty."
    static let changedCut = "More changed than Sail lists."
    static let foundMore = "More may match than Sail lists: type more to narrow it."
    static let notOwner = "Only this thread’s owner opens its files."
    static let findCap = 30

    static func showAll(_ count: Int) -> String {
        "Show all \(count.formatted())"
    }
}
