import Foundation
import Observation
import SailAPI

/// A search page's state, apart from how it draws (WIRE.md 4x `GET /v1/search`, 4za `GET /v1/artifacts?q=`): what the person typed,
/// the scope chosen, the channel it is narrowed to, and what the server found, held as a snapshot for the page's life. Nothing here
/// follows the stream: a row found is the thread or message as it was when found, and a tap reads it fresh.
///
/// A search box on a phone is the easiest place to hammer a server, so it asks with care:
/// - Nothing is asked under ``least`` characters (the server's own least), or for a query unchanged.
/// - Typing waits ``pause`` after the last key before it asks; Return, a scope or the channel let go ask at once.
/// - One read at most is in flight: a new query cancels the one before, and an answer to any query but the newest is dropped.
/// - What a query, scope and channel found is kept (at most ``kept`` of them): asked again within the page's life, it is answered
///   from what is kept, with no request.
/// - A scope that pages is read a page at a time as the person reaches its end; a page appends.
///
/// While a new query is read, what the last one found stays (``shown``), so the page never flashes to empty. The query is the
/// person's own words: it is sent in the search's request alone and kept nowhere but here.
@MainActor @Observable
public final class SearchModel {
    /// What a search looks through: everything, or one kind. Artifacts are asked of their own route, so they are a scope of their
    /// own and not part of All, which is one request.
    public enum Scope: String, CaseIterable, Sendable {
        case all, threads, messages, people, artifacts

        /// Whether its results come a page at a time.
        public var pages: Bool {
            self == .threads || self == .messages || self == .artifacts
        }

        var wire: SearchScope? {
            switch self {
            case .all: .all
            case .threads: .threads
            case .messages: .messages
            case .people: .people
            case .artifacts: nil
            }
        }
    }

    /// What was asked: a query, its scope and the channel it is narrowed to.
    public struct Key: Hashable, Sendable {
        public let query: String
        public let scope: Scope
        public let channel: String?

        public init(query: String, scope: Scope, channel: String?) {
            self.query = query
            self.scope = scope
            self.channel = channel
        }
    }

    /// What one ask found: its kinds, as many as were read, and the cursor of the next page where its scope pages and more are left.
    public struct Results: Equatable, Sendable {
        public let key: Key
        public internal(set) var threads: [SearchThread]
        public internal(set) var messages: [SearchMessage]
        public internal(set) var people: [SearchPerson]
        public internal(set) var artifacts: [Artifact]
        public internal(set) var next: String?

        public init(
            key: Key, threads: [SearchThread] = [], messages: [SearchMessage] = [], people: [SearchPerson] = [], artifacts: [Artifact] = [], next: String? = nil
        ) {
            self.key = key
            self.threads = threads
            self.messages = messages
            self.people = people
            self.artifacts = artifacts
            self.next = next
        }

        public var isEmpty: Bool {
            threads.isEmpty && messages.isEmpty && people.isEmpty && artifacts.isEmpty
        }

        /// Whether all of `scope`'s kind is read: a page that pages has no next; All's first few, fewer than it asked.
        public func whole(_ kind: Scope) -> Bool {
            if key.scope == .all { return count(kind) < SearchModel.allLimit }
            return key.scope == kind && next == nil
        }

        public func count(_ kind: Scope) -> Int {
            switch kind {
            case .threads: threads.count
            case .messages: messages.count
            case .people: people.count
            case .artifacts: artifacts.count
            case .all: threads.count + messages.count + people.count + artifacts.count
            }
        }
    }

    /// How the next page of a scope that pages stands.
    public enum Paging: Equatable, Sendable {
        case idle, reading
        case failed(SailError)
    }

    /// The fewest characters the server searches for.
    public nonisolated static let least = 2
    /// How long typing waits after the last key before it asks.
    public nonisolated static let pause = Duration.milliseconds(250)
    /// How many of each kind All asks for: a few to show, and one more that says there are more.
    public nonisolated static let allLimit = 4
    /// How many a page of a scope asks for.
    public nonisolated static let pageLimit = 20
    /// How many asks' answers a page keeps.
    public nonisolated static let kept = 12

    /// What the person typed, as typed.
    public private(set) var text = ""
    public private(set) var scope: Scope = .all
    /// The channel the search is narrowed to, by id; nil, every channel of the person's.
    public private(set) var channel: String?
    /// What is drawn: the newest answer, which is the current query's once it lands and the one before's while it is read.
    public private(set) var shown: Results?
    /// A query is waiting to be asked or is being read.
    public private(set) var searching = false
    /// Why the current query's read failed, in the server's words.
    public private(set) var failure: SailError?
    public private(set) var paging = Paging.idle

    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var cache: [Key: Results] = [:]
    @ObservationIgnored private var order: [Key] = []
    /// The ask in hand: its key, its number, and whether it is still waiting out the pause.
    @ObservationIgnored private var wanted: (key: Key, number: Int, pausing: Bool)?
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pageTask: Task<Void, Never>?

    /// A search narrowed to `channel` where one is given, asking the server as `reach` says, waiting with `sleep` (the wall clock's,
    /// unless a test says).
    public init(
        channel: String? = nil, reach: @escaping @MainActor () -> SailClient?,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.channel = channel
        self.reach = reach
        self.sleep = sleep
    }

    /// What is typed, trimmed: what the server is asked.
    public var query: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the query is long enough to ask: under it, the page shows what the person searched before.
    public var asks: Bool {
        query.unicodeScalars.count >= Self.least
    }

    /// The ask the page shows now; nil under ``least`` characters.
    public var key: Key? {
        asks ? Key(query: query, scope: scope, channel: channel) : nil
    }

    /// Whether what is shown is what the current query, scope and channel found.
    public var current: Bool {
        shown != nil && shown?.key == key
    }

    // MARK: What the person does

    /// The person typed: a query long enough is asked after the pause, unless it is what is shown or asked already.
    public func type(_ new: String) {
        guard new != text else { return }
        text = new
        settle(at: .pause)
    }

    /// Return: the query is asked now, unless it is what is shown or being read.
    public func submit() {
        settle(at: .now)
    }

    /// A scope chosen: asked now.
    public func choose(_ new: Scope) {
        guard new != scope else { return }
        scope = new
        settle(at: .now)
    }

    /// The channel let go: every channel is searched, now.
    public func everywhere() {
        guard channel != nil else { return }
        channel = nil
        settle(at: .now)
    }

    /// Try again: the current query asked again now, or its next page.
    public func retry() {
        if case .failed = paging { return more() }
        guard failure != nil, let key else { return }
        ask(key, pausing: false)
    }

    /// The next page of a scope that pages, appended, once at a time, where the shown answer is the current query's and has one.
    public func more() {
        guard let shown, shown.key == key, shown.key.scope.pages, let cursor = shown.next, paging != .reading, let client = reach() else { return }
        paging = .reading
        let key = shown.key
        pageTask = Task { [weak self] in
            let answer: Result<Results, SailError>
            do throws(SailError) {
                answer = .success(try await Self.read(key, after: cursor, from: client))
            } catch {
                answer = .failure(error)
            }
            self?.took(page: answer, of: key, after: cursor)
        }
    }

    // MARK: Asking

    private enum When {
        case now, pause
    }

    /// Brings what is asked in line with what the person wants now.
    private func settle(at when: When) {
        guard let key else {
            stop()
            (shown, failure) = (nil, nil)
            return
        }
        if let wanted, wanted.key == key {
            // Asked already: only Return hurries one still waiting out the pause.
            if when == .now, wanted.pausing { ask(key, pausing: false) }
            return
        }
        if let held = shown, held.key == key, failure == nil {
            stop()
            return
        }
        if let held = cache[key] {
            stop()
            (shown, failure) = (held, nil)
            return
        }
        ask(key, pausing: when == .pause)
    }

    /// Asks for `key`, after the pause where `pausing`: whatever was asked before is let go.
    private func ask(_ key: Key, pausing: Bool) {
        stop()
        asked += 1
        let number = asked
        wanted = (key, number, pausing)
        searching = true
        failure = nil
        let reaching = reach, waiting = sleep
        task = Task { [weak self] in
            if pausing {
                try? await waiting(Self.pause)
                guard !Task.isCancelled, self?.going(number) == true else { return }
            }
            guard let client = reaching() else {
                self?.took(.failure(.unsendable("Sail is not signed in.")), for: key, number: number)
                return
            }
            let answer: Result<Results, SailError>
            do throws(SailError) {
                answer = .success(try await Self.read(key, after: nil, from: client))
            } catch {
                answer = .failure(error)
            }
            self?.took(answer, for: key, number: number)
        }
    }

    /// Ask `number`, its pause over, is the one in hand: it is no longer waiting.
    private func going(_ number: Int) -> Bool {
        guard let wanted, wanted.number == number else { return false }
        self.wanted = (wanted.key, number, false)
        return true
    }

    /// Lets go of what is asked: the ask in hand and a page being read.
    private func stop() {
        task?.cancel()
        pageTask?.cancel()
        (task, pageTask, wanted) = (nil, nil, nil)
        searching = false
        paging = .idle
    }

    private func took(_ answer: Result<Results, SailError>, for key: Key, number: Int) {
        guard let wanted, wanted.number == number else { return }
        self.wanted = nil
        task = nil
        searching = false
        switch answer {
        case let .success(results):
            keep(results)
            (shown, failure) = (results, nil)
        case let .failure(error):
            failure = error
        }
    }

    private func took(page answer: Result<Results, SailError>, of key: Key, after cursor: String) {
        guard var held = shown, held.key == key, held.next == cursor, paging == .reading else { return }
        pageTask = nil
        switch answer {
        case let .success(page):
            held.threads += page.threads.filter { found in !held.threads.contains { $0.id == found.id } }
            held.messages += page.messages.filter { found in !held.messages.contains { $0.id == found.id } }
            held.artifacts += page.artifacts.filter { found in !held.artifacts.contains { $0.id == found.id } }
            held.next = page.next
            keep(held)
            shown = held
            paging = .idle
        case let .failure(error):
            paging = .failed(error)
        }
    }

    /// Keeps `results` for its ask, the oldest let go past ``kept``.
    private func keep(_ results: Results) {
        cache[results.key] = results
        order.removeAll { $0 == results.key }
        order.append(results.key)
        while order.count > Self.kept { cache[order.removeFirst()] = nil }
    }

    /// What the server finds for `key`: its first page, or the one after `cursor`.
    nonisolated static func read(_ key: Key, after cursor: String?, from client: SailClient) async throws(SailError) -> Results {
        guard let scope = key.scope.wire else {
            let page = try await client.send(.artifacts(matching: key.query, channel: key.channel, cursor: cursor, limit: pageLimit))
            return Results(key: key, threads: [], messages: [], people: [], artifacts: page.artifacts, next: page.next)
        }
        let limit = scope == .all ? allLimit : scope == .people ? SearchModel.peopleLimit : pageLimit
        let found = try await client.send(.search(key.query, scope: scope, channel: key.channel, limit: limit, before: cursor))
        return Results(key: key, threads: found.threads, messages: found.messages, people: found.people, artifacts: [], next: scope.pages ? found.next : nil)
    }

    /// How many people the People scope asks for: the server's most, as it does not page them.
    public nonisolated static let peopleLimit = 50
}
