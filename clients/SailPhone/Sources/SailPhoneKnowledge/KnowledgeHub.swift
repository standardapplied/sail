import Foundation
import Observation
import SailAPI
import SailChat
import SailPanels
import SailPhoneSession
import SailSession

/// The one listener to the stream's knowledge changes (`knowledge.changed`, WIRE.md 4zu) for every knowledge page: each page owns what
/// it reads (a folder's files, a file's words) for as long as it stands on a path, and lets the hub know of it, held weakly; told a file
/// changed, the hub reads again only the folders of its scope that hold its path and the page of that file, and after a break in the
/// stream, in which a change may have gone untold, every one held once. Nothing is read per row, and nothing is polled.
@MainActor
public final class KnowledgeHub {
    let reach: @MainActor () -> SailClient?
    private var folders: [Weak<KnowledgeFolderRead>] = []
    private var files: [Weak<KnowledgeFileRead>] = []
    private var histories: [Weak<KnowledgeHistoryRead>] = []
    /// The newest revision and path told of each file, by the stream or the person's own writes.
    let seen = KnowledgeSeen()
    private weak var watched: PhoneSession?
    private var subscription: Subscription?
    /// How many files each scope holds, read while the card of whose knowledge to show is up.
    let counts: KnowledgeCountsRead

    /// `reach` is the server as the signed-in person, nil while no one is.
    public init(reach: @escaping @MainActor () -> SailClient?) {
        self.reach = reach
        counts = KnowledgeCountsRead(reach: reach)
    }

    /// Listens to `session`'s knowledge changes, once however many pages ask; another session in place of the one listened to.
    func watch(_ session: PhoneSession) {
        guard session !== watched else { return }
        subscription?.cancel()
        watched = session
        _ = session.store.takeKnowledgeTold()
        subscription = session.subscribe(to: .knowledge) { [weak self, weak session] _ in
            guard let session else { return }
            self?.told(session.store.takeKnowledgeTold())
        }
    }

    /// The folder `prefix` of `scope`, read from its first page.
    func folder(_ scope: KnowledgeScope, prefix: String) -> KnowledgeFolderRead {
        let made = KnowledgeFolderRead(scope: scope, prefix: prefix, reach: reach)
        folders = folders.filter { $0.held != nil } + [Weak(made)]
        made.start()
        return made
    }

    /// File `id`, read a window of lines at a time.
    func file(_ id: String) -> KnowledgeFileRead {
        let made = KnowledgeFileRead(id: id, reach: reach)
        files = files.filter { $0.held != nil } + [Weak(made)]
        made.start()
        return made
    }

    /// File `id`'s versions, read whole.
    func history(_ id: String) -> KnowledgeHistoryRead {
        let made = KnowledgeHistoryRead(id: id, reach: reach)
        histories = histories.filter { $0.held != nil } + [Weak(made)]
        made.refresh()
        return made
    }

    /// A write of the person's took: the pages that show that file read it again, and the folders that hold it, as an event of it would
    /// have them do (it comes too, at the revision now held, and asks nothing more).
    func saved(_ file: KnowledgeFile) {
        seen.note(file.id, revision: file.revision, path: file.path)
        guard let scope = KnowledgeScope(of: file) else { return }
        let change = KnowledgeChange(id: file.id, scope: file.scope, channelID: file.channelID, path: file.path, revision: file.revision)
        apply([change], scope: scope)
    }

    /// The person moved `old` to where `new` is: the folders that held it let it go, those that hold it now take it, its page reads it.
    func moved(from old: KnowledgeFile, to new: KnowledgeFile) {
        saved(new)
        guard old.path != new.path, let scope = KnowledgeScope(of: old) else { return }
        let left = KnowledgeChange(id: old.id, scope: old.scope, channelID: old.channelID, path: old.path, revision: new.revision, deleted: true)
        for folder in folders.compactMap(\.held) where folder.scope == scope && !new.path.hasPrefix(folder.prefix) && old.path.hasPrefix(folder.prefix) {
            if old.path.dropFirst(folder.prefix.count).contains("/") { folder.refresh() } else { folder.patch(left) }
        }
    }

    /// A write of the person's was refused because file `id` is at `revision` now: that revision is noted, so nothing is offered behind
    /// it, and its pages and its history read it again, so what the person sees is the file as it is.
    func outdated(_ id: String, at revision: Int) {
        seen.note(id, revision: revision)
        for file in files.compactMap(\.held) where file.id == id { file.refresh() }
        for history in histories.compactMap(\.held) where history.id == id { history.refresh() }
    }

    /// What a refused write of file `id` is told by: the file as it is now, and whether its words changed from revision `from` (the one
    /// the person was shown) to `to` (the one it is at); each nil where it could not be read.
    func reread(_ id: String, from: Int, to: Int) async -> (file: KnowledgeFile?, changed: Bool?) {
        guard let client = reach() else { return (nil, nil) }
        let read: Endpoint<KnowledgeRead> = .knowledgeFile(id, from: 1, count: 1)
        let diffed: Endpoint<KnowledgeDiff> = .knowledgeDiff(id, from: from, to: to)
        async let file = try? client.send(read).file
        async let changed = try? client.send(diffed).changed
        return await (file, changed)
    }

    /// File `file` was put in the trash by the person.
    func deleted(_ file: KnowledgeFile) {
        guard let scope = KnowledgeScope(of: file) else { return }
        let change = KnowledgeChange(id: file.id, scope: file.scope, channelID: file.channelID, path: file.path, revision: file.revision, deleted: true)
        apply([change], scope: scope)
    }

    /// What the stream told: the folders and files it touches read again; every one after a break.
    func told(_ told: KnowledgeTold) {
        if told.afterBreak || !told.changes.isEmpty { counts.changed() }
        if told.afterBreak {
            for folder in folders.compactMap(\.held) { folder.refresh() }
            for file in files.compactMap(\.held) { file.refresh() }
            for history in histories.compactMap(\.held) { history.refresh() }
            return
        }
        guard !told.changes.isEmpty else { return }
        for change in told.changes {
            guard let scope = KnowledgeScope(of: change) else { continue }
            apply([change], scope: scope)
        }
    }

    /// Each change to the folders it touches and to its file's pages: the folder that holds its path right under it, or held its file
    /// before (as a move leaves it), patches the one file in place; a folder it is deeper under reads its level again, as the counts of
    /// its folders may have moved; a page reads its file again where its revision moved.
    private func apply(_ changes: [KnowledgeChange], scope: KnowledgeScope) {
        for change in changes {
            for folder in folders.compactMap(\.held) where folder.scope == scope {
                let under = change.path.hasPrefix(folder.prefix)
                let deeper = under && change.path.dropFirst(folder.prefix.count).contains("/")
                if deeper {
                    folder.refresh()
                } else if under || folder.holds(change.id) {
                    folder.patch(change)
                }
            }
            if !change.deleted { seen.note(change.id, revision: change.revision, path: change.path) }
            for file in files.compactMap(\.held) where file.id == change.id {
                if change.deleted { file.gone() } else if change.revision != file.revision { file.refresh() }
            }
            for history in histories.compactMap(\.held) where history.id == change.id && !change.deleted { history.refresh() }
        }
    }
}

/// How many files each scope holds (WIRE.md 4zw, AA5), as the card of whose knowledge to show says them: read once each time the card
/// comes up, and again when the stream says knowledge changed while it is up; never while it is down. A read that fails leaves the
/// counts unsaid. One read at a time: one asked while another is out is made once it answers.
@MainActor @Observable
final class KnowledgeCountsRead {
    private(set) var counts: KnowledgeCounts?
    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private var shown = false
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var owed = false

    init(reach: @escaping @MainActor () -> SailClient?) {
        self.reach = reach
    }

    /// The card came up: the counts are read, none said until they are (another company's must never show).
    func show() {
        shown = true
        counts = nil
        read()
    }

    /// A read is on its way.
    var isReading: Bool {
        reading
    }

    /// The card went down: nothing is read until it comes up again.
    func hide() {
        shown = false
    }

    /// Knowledge changed: read again where the card is up.
    func changed() {
        if shown { read() }
    }

    private func read() {
        guard !reading else {
            owed = true
            return
        }
        guard let client = reach() else { return }
        reading = true
        Task {
            repeat {
                owed = false
                do throws(SailError) {
                    counts = try await client.send(.knowledgeCounts)
                } catch {
                    counts = nil
                }
            } while owed && shown
            reading = false
        }
    }
}

/// The newest revision and path the phone was told of each knowledge file since it opened: what a history or a version checks before
/// it offers a restore (a newer revision means a change the person has not seen), and what their titles follow after a rename.
@MainActor @Observable
final class KnowledgeSeen {
    private var revisions: [String: Int] = [:]
    private var paths: [String: String] = [:]

    func note(_ id: String, revision: Int, path: String) {
        guard revision >= revisions[id] ?? 0 else { return }
        revisions[id] = revision
        paths[id] = path
    }

    /// A revision told with no path (a refusal names none): the path held stays.
    func note(_ id: String, revision: Int) {
        guard revision > revisions[id] ?? 0 else { return }
        revisions[id] = revision
    }

    func revision(_ id: String) -> Int? {
        revisions[id]
    }

    func path(_ id: String) -> String? {
        paths[id]
    }
}

/// One knowledge file's versions (WIRE.md 4zw, AA1), read whole, and again when the stream says the file changed or the page shows
/// again. What it read stands while it is read again; a read that fails before anything is held says so. One read at a time.
@MainActor @Observable
final class KnowledgeHistoryRead {
    let id: String
    private(set) var versions: KnowledgeRevisions?
    private(set) var failure: String?
    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var owed = false

    init(id: String, reach: @escaping @MainActor () -> SailClient?) {
        self.id = id
        self.reach = reach
    }

    func refresh() {
        Task { await reload() }
    }

    func reload() async {
        guard !reading else {
            owed = true
            return
        }
        reading = true
        repeat {
            owed = false
            await read()
        } while owed
        reading = false
    }

    private func read() async {
        guard let client = reach() else { return }
        failure = nil
        do throws(SailError) {
            versions = try await client.send(.knowledgeRevisions(id))
        } catch {
            if versions == nil { failure = KnowledgeSaid.words(error) }
        }
    }
}

/// A reference held without keeping it.
struct Weak<Held: AnyObject> {
    weak var held: Held?

    init(_ held: Held) {
        self.held = held
    }
}

/// The server's words for what went wrong, or the error's own where it has none.
enum KnowledgeSaid {
    static func words(_ error: SailError) -> String {
        ChatWords.refusal(error) ?? error.description
    }

    /// Whether the server said the file is not there (or not the person's to see).
    static func gone(_ error: SailError) -> Bool {
        if case let .refused(refusal) = error { refusal.code == .known(.notFound) } else { false }
    }
}

/// One folder of one scope's knowledge as its page shows it, read a level at a time (WIRE.md 4zw, AA3): the folders right under it with
/// the server's counts, and its own files, read a page at a time by the server's cursor when the person asks for more (never chained by
/// itself), the cursor kept whatever goes from the files held (the server resumes from its path even once its file is gone, WIRE.md
/// 4zy AC5); its listing built once each time they change, not as the page draws. Told one file right under it changed, it reads that
/// file alone by its id and puts it in place (or takes it out, deleted or moved away), the rows and the scroll kept; read again whole
/// (after a break, or a change deeper under it), what it showed stands until the answer. Reads are one at a time: one asked while
/// another is out is made once that one answers. A read that fails before anything is shown says so; a next page that fails says so
/// at the foot, with Try again.
@MainActor @Observable
final class KnowledgeFolderRead {
    enum State: Equatable {
        case reading
        case read
        case failed(String)
    }

    /// The most files a page asks for, the server's ceiling.
    static let page = 200

    let scope: KnowledgeScope
    let prefix: String
    private(set) var folders: [KnowledgeLevel.Folder] = [] {
        didSet { list() }
    }
    private(set) var files: [KnowledgeFile] = [] {
        didSet { list() }
    }
    /// The server left folders out past its cap.
    private(set) var foldersCut = false
    private(set) var next: String?
    private(set) var state = State.reading
    /// The page's rows, built from what is held.
    private(set) var listing = KnowledgeListing(folders: [], files: [], now: Date())
    /// A next page is on its way.
    private(set) var reachingMore = false
    /// Why the last next page could not be read.
    private(set) var moreFailure: String?
    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var owed = false
    @ObservationIgnored private var generation = 0
    /// The last file the server listed, by path and id, while more pages follow: where its cursor resumes. A delete never moves it.
    @ObservationIgnored private var edge: (path: String, id: String)?

    init(scope: KnowledgeScope, prefix: String, reach: @escaping @MainActor () -> SailClient?) {
        self.scope = scope
        self.prefix = prefix
        self.reach = reach
    }

    /// Whether file `id` is among those held.
    func holds(_ id: String) -> Bool {
        files.contains { $0.id == id }
    }

    func start() {
        refresh()
    }

    /// Reads its first page again, once the read out now answers where one is.
    func refresh() {
        Task { await reload() }
    }

    /// Reads its first page again and returns once it is answered (a pull to refresh waits on it).
    func reload() async {
        guard !reading else {
            owed = true
            return
        }
        reading = true
        repeat {
            owed = false
            await read(after: nil)
        } while owed
        reading = false
    }

    /// The next page, where there is one and none is on its way. Its answer is dropped where the first page was read again meanwhile: a
    /// page of the older listing never lands on the newer one.
    func more() {
        guard let next, !reachingMore, state == .read else { return }
        reachingMore = true
        moreFailure = nil
        let asked = generation
        Task {
            await read(after: next, of: asked)
            reachingMore = false
        }
    }

    /// One file told changed: read alone by its id and put in place, taken out where it is gone or no longer right under this folder.
    func patch(_ change: KnowledgeChange) {
        guard state == .read else { return refresh() }
        guard !change.deleted else {
            files.removeAll { $0.id == change.id }
            return
        }
        guard let client = reach() else { return }
        let asked = generation
        let endpoint: Endpoint<KnowledgeRead> = .knowledgeFile(change.id, from: 1, count: 1)
        Task {
            let answer: KnowledgeFile?
            do throws(SailError) {
                answer = try await client.send(endpoint).file
            } catch {
                answer = nil
                guard KnowledgeSaid.gone(error) else { return refresh() }
            }
            guard asked == generation else { return }
            place(answer, id: change.id)
        }
    }

    /// Puts `file` in place, where it is right under this folder and is listed by what was read: every page read, or its path at or
    /// before the edge the next page resumes from (past it, that page holds it). In the server's order.
    private func place(_ file: KnowledgeFile?, id: String) {
        var held = files.filter { $0.id != id }
        if let file, file.path.hasPrefix(prefix), !file.path.dropFirst(prefix.count).contains("/"), listed(file) {
            let key = (path: file.path, id: file.id)
            let at = held.firstIndex { (other: KnowledgeFile) -> Bool in Self.precedes(key, (path: other.path, id: other.id)) } ?? held.endIndex
            held.insert(file, at: at)
        }
        files = held
    }

    /// Whether `file` falls among what the pages read cover: all of it once no page is left, else up to the edge.
    private func listed(_ file: KnowledgeFile) -> Bool {
        guard next != nil else { return true }
        guard let edge else { return false }
        return !Self.precedes(edge, (path: file.path, id: file.id))
    }

    /// The server's order (WIRE.md 4zw AA3, `path` then `id`): by the UTF-8 bytes, which order as the code points do, never folded.
    static func precedes(_ one: (path: String, id: String), _ other: (path: String, id: String)) -> Bool {
        if !one.path.utf8.elementsEqual(other.path.utf8) { return one.path.utf8.lexicographicallyPrecedes(other.path.utf8) }
        return one.id.utf8.lexicographicallyPrecedes(other.id.utf8)
    }

    private func read(after cursor: String?, of asked: Int? = nil) async {
        guard let client = reach() else {
            state = .failed(SailError.signIn(.signedOut).description)
            return
        }
        let endpoint: Endpoint<KnowledgeLevel> = .knowledgeLevel(scope, prefix: prefix.isEmpty ? nil : prefix, cursor: cursor, limit: Self.page)
        do throws(SailError) {
            let level = try await client.send(endpoint)
            if let asked, asked != generation { return }
            if cursor == nil {
                generation += 1
                folders = level.folders
                foldersCut = level.foldersTruncated
            }
            files = cursor == nil ? level.files : files + level.files
            next = level.nextCursor
            if cursor == nil || level.nextCursor == nil { edge = nil }
            if level.nextCursor != nil, let last = level.files.last { edge = (path: last.path, id: last.id) }
            state = .read
        } catch {
            if let asked, asked != generation { return }
            if cursor != nil {
                moreFailure = KnowledgeSaid.words(error)
            } else if files.isEmpty, folders.isEmpty {
                state = .failed(KnowledgeSaid.words(error))
            }
        }
    }

    private func list() {
        listing = KnowledgeListing(folders: folders, files: files, now: Date())
    }
}

/// What a file's page draws of its words, parsed off the main actor as they arrive: Markdown's blocks, a table's rows, or lines.
enum KnowledgeShown: Equatable, Sendable {
    case markdown([MessageBlocks.Block])
    case table([[String]])
    case text([String])

    static func parse(_ content: String, path: String) -> Self {
        switch KnowledgeKind(path) {
        case .markdown: .markdown(MessageBlocks.split(content))
        case let .table(separator): .table(KnowledgeTable.rows(of: content, separator: separator))
        case .text: .text(content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }
    }
}

/// One knowledge file as its page shows it: its words read a window of lines at a time as the page scrolls (``more()``), parsed off the
/// main actor into what the page draws (``shown``); read again when told it changed, as many lines as were read, so the page keeps its
/// length; gone, when the server says it is not there or the stream says it went to the trash. A next window that fails says so.
@MainActor @Observable
final class KnowledgeFileRead {
    enum State: Equatable {
        case reading
        case read
        case failed(String)
        case gone
    }

    /// The lines a window reads.
    static let window = 300

    let id: String
    private(set) var file: KnowledgeFile?
    /// The words read so far, from the first line.
    private(set) var content = ""
    /// The words parsed for drawing, nil until the first are.
    private(set) var shown: KnowledgeShown?
    private(set) var state = State.reading
    /// The line the next window starts at, while lines are left.
    private(set) var nextLine: Int?
    private(set) var reachingMore = false
    /// Why the last next window could not be read.
    private(set) var moreFailure: String?
    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var parsed = 0
    @ObservationIgnored private var rereading = false
    @ObservationIgnored private var owed = false

    init(id: String, reach: @escaping @MainActor () -> SailClient?) {
        self.id = id
        self.reach = reach
    }

    /// The revision held, 0 before the first read.
    var revision: Int {
        file?.revision ?? 0
    }

    /// Every line of it is read.
    var whole: Bool {
        state == .read && nextLine == nil
    }

    func start() {
        read(from: 1, count: Self.window)
    }

    /// Reads it again from the top, as many lines as are held; once the read out now answers, where one is.
    func refresh() {
        guard state != .gone else { return }
        guard !rereading else {
            owed = true
            return
        }
        rereading = true
        let held = (nextLine ?? (file?.lineCount ?? 0) + 1) - 1
        read(from: 1, count: max(Self.window, held))
    }

    func gone() {
        asked += 1
        state = .gone
    }

    func more() {
        guard let nextLine, !reachingMore, state == .read else { return }
        moreFailure = nil
        read(from: nextLine, count: Self.window)
    }

    private func read(from line: Int, count: Int) {
        guard let client = reach() else {
            state = .failed(SailError.signIn(.signedOut).description)
            return
        }
        asked += 1
        let ticket = asked
        if line > 1 { reachingMore = true }
        let endpoint: Endpoint<KnowledgeRead> = .knowledgeFile(id, from: line, count: count)
        Task { [weak self] in
            let result: Result<KnowledgeRead, SailError>
            do throws(SailError) {
                result = .success(try await client.send(endpoint))
            } catch {
                result = .failure(error)
            }
            self?.answered(result, ticket: ticket, from: line)
        }
    }

    private func answered(_ result: Result<KnowledgeRead, SailError>, ticket: Int, from line: Int) {
        if line == 1, rereading {
            rereading = false
            if owed {
                owed = false
                return refresh()
            }
        }
        guard ticket == asked else { return }
        reachingMore = false
        switch result {
        case let .success(window):
            if line > 1, window.file.revision != file?.revision { return refresh() }
            file = window.file
            content = line > 1 ? content + "\n" + window.content : window.content
            nextLine = window.endLine < window.totalLines ? window.endLine + 1 : nil
            state = .read
            parse()
        case let .failure(error):
            if KnowledgeSaid.gone(error) {
                state = .gone
            } else if line > 1 {
                moreFailure = KnowledgeSaid.words(error)
            } else if file == nil {
                state = .failed(KnowledgeSaid.words(error))
            }
        }
    }

    private func parse() {
        parsed += 1
        let turn = parsed
        let (words, path) = (content, file?.path ?? "")
        Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { KnowledgeShown.parse(words, path: path) }.value
            guard let self, turn == self.parsed else { return }
            self.shown = made
        }
    }
}
