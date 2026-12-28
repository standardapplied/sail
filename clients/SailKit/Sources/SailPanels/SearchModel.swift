import Foundation
import Observation
import SailAPI

/// A search page's state, apart from how it draws (WIRE.md 4x `GET /v1/search`, 4za `GET /v1/artifacts?q=`, 4zx knowledge): what the person typed,
/// the scope chosen, the channel it is narrowed to, and what the server found, held as a snapshot for the page's life. Nothing here
/// follows the stream: a row found is the thread or message as it was when found, and a tap reads it fresh.
///
/// A search box on a phone is the easiest place to hammer a server, so it asks with care:
/// - Nothing is asked under ``least`` characters or over ``most`` (the server's own bounds, which it refuses), or for a query
///   unchanged; a NUL, which the server refuses, is taken out first.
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
    /// own and not part of All, which is one request; knowledge is part of All where the server found some (WIRE.md 4zx).
    public enum Scope: String, CaseIterable, Sendable {
        case all, threads, messages, people, artifacts, knowledge

        /// Whether its results come a page at a time.
        public var pages: Bool {
            self == .threads || self == .messages || self == .artifacts || self == .knowledge
        }

        var wire: SearchScope? {
            switch self {
            case .all: .all
            case .threads: .threads
            case .messages: .messages
            case .people: .people
            case .artifacts: nil
            case .knowledge: .knowledge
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
        /// The artifacts `GET /v1/search` found beside the rest (WIRE.md 4zp, T2), a first few, which a composer's `@` list offers; the
        /// search page asks the Artifacts scope for its own, so none of its counts or sections read these.
        public internal(set) var artifactHits: [SearchArtifact]
        public internal(set) var knowledge: [SearchKnowledge]
        /// Whether the server said more of each kind are left past what it gave, where it said (`more`, WIRE.md 4zp T3, 4zx).
        public internal(set) var more: SearchResults.More?
        public internal(set) var next: String?

        public init(
            key: Key, threads: [SearchThread] = [], messages: [SearchMessage] = [], people: [SearchPerson] = [], artifacts: [Artifact] = [],
            artifactHits: [SearchArtifact] = [], knowledge: [SearchKnowledge] = [], more: SearchResults.More? = nil, next: String? = nil
        ) {
            self.key = key
            self.threads = threads
            self.messages = messages
            self.people = people
            self.artifacts = artifacts
            self.artifactHits = artifactHits
            self.knowledge = knowledge
            self.more = more
            self.next = next
        }

        public var isEmpty: Bool {
            threads.isEmpty && messages.isEmpty && people.isEmpty && artifacts.isEmpty && knowledge.isEmpty
        }

        /// Whether all of `scope`'s kind is read: a page that pages has no next; All's first few, fewer than it asked, or for knowledge
        /// what the server's `more` says where it says it; People, fewer than the most the server gives, as it does not page them.
        public func whole(_ kind: Scope) -> Bool {
            if key.scope == .all, kind == .knowledge, let more = more?.knowledge { return !more }
            if key.scope == .all { return count(kind) < SearchModel.allLimit }
            if kind == .people { return key.scope == kind && count(kind) < SearchModel.peopleLimit }
            return key.scope == kind && next == nil
        }

        /// How many of `kind` were found, as a section's head says it: the count where it is all of them, "50+" where the People the
        /// server gives fill its most, else nothing (the server tells no totals).
        public func counted(_ kind: Scope) -> String? {
            let found = count(kind)
            if whole(kind) { return String(found) }
            return kind == .people && key.scope == .people ? "\(found)+" : nil
        }

        public func count(_ kind: Scope) -> Int {
            switch kind {
            case .threads: threads.count
            case .messages: messages.count
            case .people: people.count
            case .artifacts: artifacts.count
            case .knowledge: knowledge.count
            case .all: threads.count + messages.count + people.count + artifacts.count + knowledge.count
            }
        }
    }

    /// How the next page of a scope that pages stands.
    public enum Paging: Equatable, Sendable {
        case idle, reading
        case failed(SailError)
    }

    /// The fewest characters the server searches for, and the most.
    public nonisolated static let least = 2, most = 200
    /// How long typing waits after the last key before it asks.
    public nonisolated static let pause = Duration.milliseconds(250)
    /// How many of each kind All asks for: a few to show, and one more that says there are more.
    public nonisolated static let allLimit = 4
    /// How many a page of a scope asks for.
    public nonisolated static let pageLimit = 20
    /// How many people the People scope asks for: the server's most, as it does not page them.
    public nonisolated static let peopleLimit = 50
    /// How many asks' answers a page keeps.
    public nonisolated static let kept = 12

    /// What the person typed, as typed.
    public private(set) var text = ""
    public private(set) var scope: Scope = .all
    /// The channel the search is narrowed to, by id; nil, every channel of the person's.
    public private(set) var channel: String?
    /// What is drawn: the newest answer, which is the current query's once it lands and the one before's while it is read.
    public private(set) var shown: Results?
    /// A query is waiting out the pause after the last key: nothing is asked yet.
    public private(set) var pausing = false
    /// A query's read is in flight: what a busy mark says, and only this.
    public private(set) var reading = false
    /// Why the current query's read failed, in the server's words.
    public private(set) var failure: SailError?
    public private(set) var paging = Paging.idle

    @ObservationIgnored private let reach: @MainActor () -> SailClient?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var cache: [Key: Results] = [:]
    @ObservationIgnored private var order: [Key] = []
    /// The ask in hand, by its key and number, and the page read in hand, by its number: an answer to any other is dropped.
    @ObservationIgnored private var wanted: (key: Key, number: Int)?
    @ObservationIgnored private var paged: Int?
    @ObservationIgnored private var asked = 0
    /// The reads in flight, cancelled when they are let go and when the model goes.
    @ObservationIgnored private let inFlight = InFlight()
    /// Every answer that came back, taken or dropped: what a test waits on.
    @ObservationIgnored package private(set) var heard = 0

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

    /// A query is waiting out the pause or being read.
    public var searching: Bool {
        pausing || reading
    }

    /// What is typed, trimmed and without NUL: what the server is asked.
    public var query: String {
        Self.query(text)
    }

    /// `text` as it would be asked: trimmed and without NUL. A page that decides from its field's own words reads them so.
    public nonisolated static func query(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{0}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the query is long enough to ask: under it, the page shows what the person searched before.
    public var asks: Bool {
        query.unicodeScalars.count >= Self.least
    }

    /// Whether the query is longer than the server searches: nothing is asked, and the page says so.
    public var tooLong: Bool {
        query.unicodeScalars.count > Self.most
    }

    /// The ask the page shows now; nil outside the server's bounds.
    public var key: Key? {
        asks && !tooLong ? Key(query: query, scope: scope, channel: channel) : nil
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
        guard failure != nil, let wantedKey = key else { return }
        ask(wantedKey, pausing: false)
    }

    /// The next page of a scope that pages, appended, once at a time, where the shown answer is the current query's and has one.
    public func more() {
        guard let held = shown, held.key == key, held.key.scope.pages, let cursor = held.next, paging != .reading, let client = reach() else { return }
        let pageKey = held.key
        asked += 1
        let number = asked
        paged = number
        paging = .reading
        inFlight.page = Task { [weak self] in
            let answer: Result<Results, SailError>
            do throws(SailError) {
                answer = .success(try await Self.read(pageKey, after: cursor, from: client))
            } catch {
                answer = .failure(error)
            }
            self?.took(page: answer, number: number, cancelled: Task.isCancelled)
        }
    }

    // MARK: Asking

    private enum When {
        case now, pause
    }

    /// Brings what is asked in line with what the person wants now.
    private func settle(at when: When) {
        guard let wantedKey = key else {
            stopAsking()
            stopPaging()
            if !tooLong { (shown, failure) = (nil, nil) }
            return
        }
        if let wanted, wanted.key == wantedKey {
            // Asked already: only Return hurries one still waiting out the pause.
            if when == .now, pausing { ask(wantedKey, pausing: false) }
            return
        }
        if let held = shown, held.key == wantedKey, failure == nil {
            // What is shown is what is wanted: a page of it being read goes on.
            stopAsking()
            return
        }
        stopPaging()
        if let held = cache[wantedKey] {
            stopAsking()
            (shown, failure) = (held, nil)
            return
        }
        ask(wantedKey, pausing: when == .pause)
    }

    /// Asks for `key`, after the pause where `pausing`: whatever was asked before is let go.
    private func ask(_ key: Key, pausing: Bool) {
        stopAsking()
        stopPaging()
        asked += 1
        let number = asked
        wanted = (key, number)
        (self.pausing, reading) = (pausing, !pausing)
        failure = nil
        let reaching = reach, waiting = sleep
        inFlight.main = Task { [weak self] in
            if pausing {
                try? await waiting(Self.pause)
                guard !Task.isCancelled, self?.going(number) == true else { return }
            }
            guard let client = reaching() else {
                self?.took(.failure(.unsendable("Sail is not signed in.")), number: number, cancelled: false)
                return
            }
            let answer: Result<Results, SailError>
            do throws(SailError) {
                answer = .success(try await Self.read(key, after: nil, from: client))
            } catch {
                answer = .failure(error)
            }
            self?.took(answer, number: number, cancelled: Task.isCancelled)
        }
    }

    /// Ask `number`'s pause is over: if it is still the one in hand, it is read now.
    private func going(_ number: Int) -> Bool {
        guard let wanted, wanted.number == number else { return false }
        (pausing, reading) = (false, true)
        return true
    }

    /// Lets go of the ask in hand, waiting or in flight.
    private func stopAsking() {
        inFlight.main?.cancel()
        inFlight.main = nil
        wanted = nil
        (pausing, reading) = (false, false)
    }

    /// Lets go of the page being read.
    private func stopPaging() {
        inFlight.page?.cancel()
        inFlight.page = nil
        paged = nil
        paging = .idle
    }

    private func took(_ answer: Result<Results, SailError>, number: Int, cancelled: Bool) {
        heard += 1
        guard !cancelled, let wanted, wanted.number == number else { return }
        self.wanted = nil
        inFlight.main = nil
        (pausing, reading) = (false, false)
        switch answer {
        case let .success(results):
            keep(results)
            (shown, failure) = (results, nil)
        case let .failure(error):
            failure = error
        }
    }

    private func took(page answer: Result<Results, SailError>, number: Int, cancelled: Bool) {
        heard += 1
        guard !cancelled, paged == number, var held = shown else { return }
        paged = nil
        inFlight.page = nil
        switch answer {
        case let .success(page):
            held.threads += page.threads.filter { found in !held.threads.contains { $0.id == found.id } }
            held.messages += page.messages.filter { found in !held.messages.contains { $0.id == found.id } }
            held.artifacts += page.artifacts.filter { found in !held.artifacts.contains { $0.id == found.id } }
            held.knowledge += page.knowledge.filter { found in !held.knowledge.contains { $0.id == found.id } }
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
        let limit = scope == .all ? allLimit : scope == .people ? peopleLimit : pageLimit
        let found = try await client.send(.search(key.query, scope: scope, channel: key.channel, limit: limit, before: cursor))
        return Results(
            key: key, threads: found.threads, messages: found.messages, people: found.people, artifacts: [], artifactHits: found.artifacts, knowledge: found.knowledge,
            more: found.more, next: scope.pages ? found.next : nil
        )
    }
}

/// The reads a search has in flight: held apart from the model so that, as the model goes, they go with it, cancelled, not left to
/// answer no one.
private final class InFlight {
    var main: Task<Void, Never>?
    var page: Task<Void, Never>?

    deinit {
        main?.cancel()
        page?.cancel()
    }
}
