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
    private weak var watched: PhoneSession?
    private var subscription: Subscription?

    /// `reach` is the server as the signed-in person, nil while no one is.
    public init(reach: @escaping @MainActor () -> SailClient?) {
        self.reach = reach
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

    /// A write of the person's took: the pages that show that file read it again, and the folders that hold it, as an event of it would
    /// have them do (it comes too, at the revision now held, and asks nothing more).
    func saved(_ file: KnowledgeFile) {
        guard let scope = KnowledgeScope(of: file) else { return }
        let change = KnowledgeChange(id: file.id, scope: file.scope, channelID: file.channelID, path: file.path, revision: file.revision)
        apply([change], scope: scope)
    }

    /// File `file` was put in the trash by the person.
    func deleted(_ file: KnowledgeFile) {
        guard let scope = KnowledgeScope(of: file) else { return }
        let change = KnowledgeChange(id: file.id, scope: file.scope, channelID: file.channelID, path: file.path, revision: file.revision, deleted: true)
        apply([change], scope: scope)
    }

    /// What the stream told: the folders and files it touches read again; every one after a break.
    func told(_ told: KnowledgeTold) {
        if told.afterBreak {
            for folder in folders.compactMap(\.held) { folder.refresh() }
            for file in files.compactMap(\.held) { file.refresh() }
            return
        }
        for change in told.changes {
            guard let scope = KnowledgeScope(of: change) else { continue }
            apply([change], scope: scope)
        }
    }

    private func apply(_ changes: [KnowledgeChange], scope: KnowledgeScope) {
        for change in changes {
            for folder in folders.compactMap(\.held) where folder.scope == scope && change.path.hasPrefix(folder.prefix) { folder.refresh() }
            for file in files.compactMap(\.held) where file.id == change.id {
                if change.deleted { file.gone() } else if change.revision != file.revision { file.refresh() }
            }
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

/// One folder of one scope's knowledge as its page shows it: the files under it, read a page at a time by the server's cursor as the
/// list scrolls (``more()``), and read again from the first page when told something under it changed, what it showed standing until
/// the answer. A read that fails before anything is shown says so; one that fails later keeps what is shown.
@MainActor @Observable
final class KnowledgeFolderRead {
    enum State: Equatable {
        case reading
        case read
        case failed(String)
    }

    /// The most files a page asks for, the server's ceiling: a folder of many files in deep folders folds to a few rows.
    static let page = 200

    let scope: KnowledgeScope
    let prefix: String
    private(set) var files: [KnowledgeFile] = []
    private(set) var next: String?
    private(set) var state = State.reading
    /// A next page is on its way.
    private(set) var reachingMore = false
    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private var asked = 0

    init(scope: KnowledgeScope, prefix: String, reach: @escaping @MainActor () -> SailClient?) {
        self.scope = scope
        self.prefix = prefix
        self.reach = reach
    }

    /// Every file under it is read: its folders can say how many they hold.
    var complete: Bool {
        state == .read && next == nil
    }

    func start() {
        read(after: nil)
    }

    func refresh() {
        read(after: nil)
    }

    /// The next page, where there is one and none is on its way.
    func more() {
        guard let next, !reachingMore, state == .read else { return }
        read(after: next)
    }

    private func read(after cursor: String?) {
        guard let client = reach() else {
            state = .failed(SailError.signIn(.signedOut).description)
            return
        }
        asked += 1
        let ticket = asked
        if cursor != nil { reachingMore = true }
        let endpoint: Endpoint<KnowledgePage> = .knowledge(scope, prefix: prefix.isEmpty ? nil : prefix, cursor: cursor, limit: Self.page)
        Task { [weak self] in
            let result: Result<KnowledgePage, SailError>
            do throws(SailError) {
                result = .success(try await client.send(endpoint))
            } catch {
                result = .failure(error)
            }
            self?.answered(result, ticket: ticket, more: cursor != nil)
        }
    }

    private func answered(_ result: Result<KnowledgePage, SailError>, ticket: Int, more: Bool) {
        guard ticket == asked else { return }
        reachingMore = false
        switch result {
        case let .success(listed):
            files = more ? files + listed.files : listed.files
            next = listed.nextCursor
            state = .read
        case let .failure(error):
            if files.isEmpty { state = .failed(KnowledgeSaid.words(error)) }
        }
    }
}

/// One knowledge file as its page shows it: its words read a window of lines at a time as the page scrolls (``more()``), and read again
/// from the top when told it changed; gone, when the server says it is not there or the stream says it went to the trash.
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
    private(set) var state = State.reading
    /// The line the next window starts at, while lines are left.
    private(set) var nextLine: Int?
    private(set) var reachingMore = false
    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private var asked = 0

    init(id: String, reach: @escaping @MainActor () -> SailClient?) {
        self.id = id
        self.reach = reach
    }

    /// The revision held, 0 before the first read.
    var revision: Int {
        file?.revision ?? 0
    }

    func start() {
        read(from: 1)
    }

    func refresh() {
        guard state != .gone else { return }
        read(from: 1)
    }

    func gone() {
        asked += 1
        state = .gone
    }

    func more() {
        guard let nextLine, !reachingMore, state == .read else { return }
        read(from: nextLine)
    }

    private func read(from line: Int) {
        guard let client = reach() else {
            state = .failed(SailError.signIn(.signedOut).description)
            return
        }
        asked += 1
        let ticket = asked
        if line > 1 { reachingMore = true }
        let endpoint: Endpoint<KnowledgeRead> = .knowledgeFile(id, from: line, count: Self.window)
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
        guard ticket == asked else { return }
        reachingMore = false
        switch result {
        case let .success(window):
            // A window read past a change of the file starts again from the top.
            if line > 1, window.file.revision != file?.revision { return read(from: 1) }
            file = window.file
            content = line > 1 ? content + "\n" + window.content : window.content
            nextLine = window.endLine < window.totalLines ? window.endLine + 1 : nil
            state = .read
        case let .failure(error):
            if KnowledgeSaid.gone(error) { state = .gone } else if file == nil { state = .failed(KnowledgeSaid.words(error)) }
        }
    }
}
