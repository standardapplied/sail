import Foundation
import SailAPI
import Synchronization

/// A chat server for tests, as a ``Transport``. It holds each chat's items and reads them as the
/// server does: at once when it holds items after the seq asked from or the chat has ended, else
/// held until an item is appended or the hold's bound passes (``boundPasses()``, the test's clock,
/// never the wall's). It takes a message with its seq, queued while the test says a turn is open
/// (``turnOpen(_:_:)``: it decides no turn itself), opens a new chat of its own session, says a
/// turn is stopping while the test holds it open, and ends a chat (`POST /v1/sessions/{id}:end` or
/// ``end(_:)``). It drops every held read as a restart does, answers every call as an ended sign-in
/// (401), and answers a chat gone as not found (404), each in a golden's words. It takes an answer
/// to a request held, logged as `answered` by its person, and refuses one answered or withdrawn
/// already, or Always where none is offered; it puts a chat in a mode between turns, logged as
/// `mode_set`, and refuses one while a turn is open. Seeded from `chat-items*.json` goldens;
/// every item it logs starts as the server's own of its type, in `chat/items.json`. It answers a
/// workspace's agents asked with their sign-ins as a golden says them (``agents(as:)``), what a
/// chat reads of its harness's sign-in, and lists a person's sessions once told to
/// (``lists(_:owner:failing:titles:)``) from the server's recorded listings, held when told (``holdListings()``). Any other route is unreachable through it.
public final class ChatDesk: Transport, Sendable {
    private struct Chat {
        var workspace = "dock"
        var items: [(seq: Int64, json: Data)] = []
        var ended = false
        var turnOpen = false
    }

    private struct Hold {
        let session: String
        let after: Int64
        let answer: CheckedContinuation<Result<HTTPResponse, SailError>, Never>
    }

    private struct State {
        var chats: [String: Chat] = [:]
        var holds: [Int: Hold] = [:]
        var nextHold = 0
        var signedOut = false
        var requests: [HTTPRequest] = []
        var watchers: [(count: Int, waiter: CheckedContinuation<Void, Never>)] = []
        var opened = 0
        var refusing: [Call: String] = [:]
        var agents = "workspace-agents-dock-signed-in"
        var listed: Listed?
        var heldListings: [Int: CheckedContinuation<Void, Never>] = [:]
        var cancelledListings: Set<Int> = []
        var listingsInFlight = 0, mostListings = 0, nextListing = 0
    }

    /// What it lists as the server lists a person's sessions (``lists(_:owner:failing:titles:)``).
    private struct Listed {
        let workspaces: [String]
        let owner: String
        let failing: Set<String>
        let titles: [String: String]
        var holding = false
        var heedsCancel = true
        var held: Set<String>?
    }

    /// A call the app makes of a chat, which a test can have refused once.
    public enum Call: Hashable, Sendable {
        case open, send, interrupt, end, answer, mode, model
    }

    private let state = Mutex(State())
    /// What stamps each item it logs, the goldens' own time where nil.
    private let now: (@Sendable () -> Date)?
    /// Who answers and changes modes through it.
    public let person: String

    /// Holding the chats `goldens` read, each by the session its path names, in order, their items
    /// up to seq `last`; each item stamped by `now` where given, as a live server stamps it.
    public init(_ goldens: String..., through last: Int64 = .max, person: String = "dana", now: (@Sendable () -> Date)? = nil) throws {
        self.now = now
        self.person = person
        for name in goldens {
            let exchange = try Exchange(name)
            guard let session = exchange.path.split(separator: "/").dropFirst(2).first.map(String.init),
                  let page = try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any],
                  let items = page["items"] as? [[String: Any]]
            else { throw GoldenError(reason: "\(name) is no page of a chat") }
            state.withLock { state in
                if state.chats[session] == nil { state.chats[session] = Chat() }
            }
            for item in items where Int64(item["seq"] as? Int ?? 0) <= last {
                try log(in: session) { _, _ in item }
            }
            if page["ended"] as? Bool == true { end(session) }
        }
    }

    /// Every request it was sent, in order.
    public var requests: [HTTPRequest] {
        state.withLock { $0.requests }
    }

    /// How many reads it holds now.
    public var held: Int {
        state.withLock { $0.holds.count }
    }

    /// Logs an item of `type` in chat `session`, a new one where it holds none: the server's first
    /// of that type in `chat/items.json`, `fields` given in place of its own, at the next seq; and
    /// answers the reads it holds there. The item's seq.
    @discardableResult
    public func append(_ type: String, to session: String, _ fields: [String: any Sendable] = [:]) throws -> Int64 {
        let item = try Self.written(type)
        return try log(in: session) { _, seq in Self.item(item, seq: seq, fields) }.seq
    }

    /// The words of the messages chat `session` logged, in order: a message is in its log only once
    /// its request is answered, after ``requests`` holds it.
    public func messages(in session: String) -> [String] {
        state.withLock { state in
            (state.chats[session]?.items ?? []).compactMap { item in
                (try? JSONSerialization.jsonObject(with: item.json) as? [String: Any]).flatMap { $0["type"] as? String == "message" ? $0["text"] as? String : nil }
            }
        }
    }

    /// The seqs of the messages chat `session` logged while a turn was open, in order.
    public func queued(in session: String) -> [Int64] {
        state.withLock { state in
            (state.chats[session]?.items ?? []).compactMap { (try? JSONDecoder().decode(Head.self, from: $0.json))?.queued == true ? $0.seq : nil }
        }
    }

    /// Whether a turn is open in chat `session`, which it holds, so a message sent there is queued.
    public func turnOpen(_ session: String, _ open: Bool) {
        state.withLock { $0.chats[session]?.turnOpen = open }
    }

    /// The server's first item of `type` among those it writes one of each of.
    private static func written(_ type: String) throws -> [String: Any] {
        let items = try Goldens.object("chat/items.json")["items"] as? [[String: Any]] ?? []
        guard let item = items.first(where: { $0["type"] as? String == type }) else {
            throw GoldenError(reason: "the server writes no \(type) in chat/items.json")
        }
        return item
    }

    /// `written` with `fields` in place of its own, numbered `seq`. The server's own message carries
    /// files: one made here carries only those `fields` name, as a message that has none has no key.
    private static func item(_ written: [String: Any], seq: Int64, _ fields: [String: Any]) -> [String: Any] {
        written.filter { $0.key != "attachments" }.merging(fields) { _, given in given }.merging(["seq": seq]) { _, seq in seq }
    }

    /// Answers every read it holds with no items, as the server does when its hold's bound passes.
    public func boundPasses() {
        answer { _ in true }
    }

    /// Drops every read it holds, as a server that restarts does; the chats stay.
    public func restart() {
        let dropped = state.withLock { state in
            defer { state.holds = [:] }
            return state.holds.values.map(\.answer)
        }
        dropped.forEach { $0.resume(returning: .failure(.unreachable("the chat server restarted"))) }
    }

    /// Ends chat `session`: the reads it holds there are answered as ended, and it takes no message.
    public func end(_ session: String) {
        state.withLock { $0.chats[session]?.ended = true }
        answer { $0.session == session }
    }

    /// Erases chat `session`: every call about it is not found, the reads it holds included.
    public func erase(_ session: String) {
        state.withLock { _ = $0.chats.removeValue(forKey: session) }
        answer { $0.session == session }
    }

    /// A workspace's agents are answered as the golden `name` from now on.
    public func agents(as name: String) {
        state.withLock { $0.agents = name }
    }

    /// The next `call` is refused as the golden `name` answers.
    public func refuse(_ call: Call, as name: String) {
        state.withLock { $0.refusing[call] = name }
    }

    /// From now on it lists project harbor, its `workspaces`, each running and `owner`'s, and in
    /// each the chats opened there (a seeded chat's is dock) as live chats of `owner`'s; the sessions
    /// of those in `failing` cannot be listed; a workspace in `titles` is a thread's computer listed
    /// with its thread's title.
    public func lists(_ workspaces: [String], owner: String = "uday", failing: Set<String> = [], titles: [String: String] = [:]) {
        state.withLock { $0.listed = Listed(workspaces: workspaces, owner: owner, failing: failing, titles: titles) }
    }

    /// From now on each sessions listing is held, as a control plane that does not answer, until
    /// ``answerListings()`` or, where it `heedsCancel`, its caller cancels it: one that does not, as
    /// a request whose connection takes a while to give up, stays in flight cancelled. Given
    /// `names`, only the sessions listings of the workspaces named are held, and the workspaces
    /// listing of a project named (harbor) too.
    public func holdListings(heedsCancel: Bool = true, of names: Set<String>? = nil) {
        state.withLock { state in
            state.listed?.holding = true
            state.listed?.heedsCancel = heedsCancel
            state.listed?.held = names
        }
    }

    /// How many listings it holds now.
    public var heldListings: Int {
        state.withLock { $0.heldListings.count }
    }

    /// Answers each listing it holds, and from now on holds none.
    public func answerListings() {
        state.withLock { state in
            state.listed?.holding = false
            defer { state.heldListings = [:] }
            return Array(state.heldListings.values)
        }.forEach { $0.resume() }
    }

    /// Whether it lists a person's sessions now (``lists(_:owner:failing:titles:)``).
    public var listsSessions: Bool {
        state.withLock { $0.listed != nil }
    }

    /// How many listings a sweep asks (the projects, harbor's workspaces, a workspace's sessions) are
    /// in flight now, and the most ever at once.
    public var listingsInFlight: (now: Int, most: Int) {
        state.withLock { ($0.listingsInFlight, $0.mostListings) }
    }

    /// The chats it holds, by session, in the order they were opened or seeded.
    public var chats: [String] {
        state.withLock { Array($0.chats.keys).sorted() }
    }

    /// Ends the caller's sign-in: every call is answered as one with no session, the held included.
    public func signOut() {
        state.withLock { $0.signedOut = true }
        answer { _ in true }
    }

    /// Returns once it holds `count` reads, or the waiting test is cancelled.
    public func holding(_ count: Int) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                let reached = state.withLock { state in
                    let reached = state.holds.count >= count || Task.isCancelled
                    if !reached { state.watchers.append((count, waiter)) }
                    return reached
                }
                if reached { waiter.resume() }
            }
        } onCancel: {
            let watchers = state.withLock { state in
                defer { state.watchers = [] }
                return state.watchers.map(\.waiter)
            }
            watchers.forEach { $0.resume() }
        }
    }

    public func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        state.withLock { $0.requests.append(request) }
        if state.withLock({ $0.signedOut }) { return Self.signedOut }
        if request.method == .get, request.path.hasSuffix("/agents?sign_ins=true") || request.path.hasSuffix("/agents") { return Self.recorded(state.withLock { $0.agents }) }
        if request.method == .get, listing(request.path) != nil { return try await listed(request.path) }
        let route = try Route(request)
        if let call = route.call, let refusal = state.withLock({ $0.refusing.removeValue(forKey: call) }) { return Self.recorded(refusal) }
        if case .open = route.what { return opened(in: request.path.split(separator: "/").map(String.init)[4]) }
        guard state.withLock({ $0.chats[route.session] != nil }) else { return Self.notFound }
        switch (request.method, route.what) {
        case let (.get, .read(after)): return try await read(route.session, after: after).get()
        case (.post, .send): return try send(request, in: route.session)
        case (.post, .interrupt): return Self.ok(["schema_version": 1, "stopping": state.withLock { $0.chats[route.session]?.turnOpen == true }])
        case (.post, .end):
            end(route.session)
            return HTTPResponse(status: 204, body: Data())
        case let (.post, .answer(id)): return try answer(id, request, in: route.session)
        case (.put, .mode): return try mode(request, in: route.session)
        case (.put, .model): return try model(request, in: route.session)
        default: throw .unreachable("ChatDesk answers no \(request.route)")
        }
    }

    /// A new chat in `workspace`, as the server opens one: a session of its own, holding no item yet.
    private func opened(in workspace: String) -> HTTPResponse {
        let session = state.withLock { state in
            state.opened += 1
            let session = String(format: "00000000-0000-7000-8000-%012d", 100 + state.opened)
            state.chats[session] = Chat(workspace: workspace)
            return session
        }
        return Self.ok(["schema_version": 1, "session": session], status: 201)
    }

    public func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        state.withLock { $0.requests.append(request) }
        throw .unreachable("ChatDesk streams nothing: \(request.route)")
    }

    private func read(_ session: String, after: Int64) async -> Result<HTTPResponse, SailError> {
        let id = state.withLock { state in
            defer { state.nextHold += 1 }
            return state.nextHold
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                let (page, reached) = state.withLock { state -> (Result<HTTPResponse, SailError>?, [CheckedContinuation<Void, Never>]) in
                    if Task.isCancelled { return (.failure(.unreachable("the read was cancelled")), []) }
                    if let page = Self.page(state, session, after: after) { return (.success(page), []) }
                    state.holds[id] = Hold(session: session, after: after, answer: answer)
                    let reached = state.watchers.filter { $0.count <= state.holds.count }.map(\.waiter)
                    state.watchers.removeAll { $0.count <= state.holds.count }
                    return (nil, reached)
                }
                reached.forEach { $0.resume() }
                if let page { answer.resume(returning: page) }
            }
        } onCancel: {
            state.withLock { $0.holds.removeValue(forKey: id) }?.answer.resume(returning: .failure(.unreachable("the read was cancelled")))
        }
    }

    private func send(_ request: HTTPRequest, in session: String) throws(SailError) -> HTTPResponse {
        guard let body = request.body, let said = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let text = said["text"] as? String else {
            throw .unreachable("ChatDesk takes a message as {\"text\"}")
        }
        let attached = (said["attachments"] as? [String]).map { ["attachments": $0] } ?? [:]
        if state.withLock({ $0.chats[session]?.ended == true }) { return Self.recorded("refusal-chat-ended") }
        do {
            let written = try Self.written("message")
            let message = try log(in: session) { chat, seq in Self.item(written, seq: seq, ["text": text, "queued": chat.turnOpen].merging(attached) { $1 }) }
            return Self.ok(["queued": message.queued ?? false, "schema_version": 1, "seq": message.seq])
        } catch {
            throw .unsendable("\(error)")
        }
    }

    /// Logs the answer `request` gives request `id` as its person's, refusing it as the server does
    /// for a chat ended, a request answered or withdrawn, Always where none is offered, and an
    /// answer to a question naming labels and own words both. The request is the one last asked by
    /// `id`: what befell one asked before it by the same id is not its own.
    private func answer(_ id: String, _ request: HTTPRequest, in session: String) throws(SailError) -> HTTPResponse {
        let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let items = state.withLock { state in (state.chats[session]?.items ?? []).compactMap { try? JSONSerialization.jsonObject(with: $0.json) as? [String: Any] } }
        let at = items.lastIndex { $0["id"] as? String == id && $0["type"] as? String != "withdrawn" }, since = items[(at ?? 0)...]
        let asked = at.map { items[$0] }
        if state.withLock({ $0.chats[session]?.ended == true }) { return Self.recorded("refusal-chat-answer-ended") }
        if since.contains(where: { $0["type"] as? String == "answered" && $0["request"] as? String == id }) { return Self.recorded("refusal-chat-request-answered") }
        if since.contains(where: { $0["type"] as? String == "withdrawn" && $0["id"] as? String == id }) { return Self.recorded("refusal-chat-request-withdrawn") }
        if body["decision"] as? String == "allow_always", (asked?["always"] as? [Any])?.isEmpty != false { return Self.recorded("refusal-chat-always-not-offered-redirect") }
        var fields: [String: any Sendable] = ["request": id, "decision": body["decision"] as? String ?? "", "by": person]
        if let message = body["message"] as? String { fields["message"] = message }
        if let answers = body["answers"] as? [String: [String: Any]], answers.values.contains(where: { ($0["chosen"] as? [Any])?.isEmpty == false && $0["own"] != nil }) {
            return Self.ok(["error": ["code": "invalid_request", "field_errors": [Any](), "message": "An answer to a question is the labels chosen or the person's own words, not both."], "schema_version": 1], status: 422)
        }
        if let answers = body["answers"] as? [String: [String: Any]] {
            fields["answers"] = answers.keys.sorted().map { question -> [String: any Sendable] in
                let given = answers[question] ?? [:]
                var answer: [String: any Sendable] = ["question": question, "chosen": given["chosen"] as? [String] ?? []]
                if let own = given["own"] as? String { answer["own"] = own }
                return answer
            }
        }
        return try logged("answered", in: session) { _ in fields }
    }

    /// Logs the mode `request` names as its person's, asked of the chat's process as the request
    /// "mode-" and the item's seq, refusing it while a turn is open.
    private func mode(_ request: HTTPRequest, in session: String) throws(SailError) -> HTTPResponse {
        if state.withLock({ $0.chats[session]?.turnOpen == true }) { return Self.recorded("refusal-chat-mode-turn-open") }
        let mode = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["mode"] as? String ?? ""
        return try logged("mode_set", in: session) { ["mode": mode, "by": person, "request": "mode-\($0)"] }
    }

    /// Logs an item of `type` with the `fields` of its seq in chat `session`, answered with its seq
    /// as the server answers.
    /// Logs the model `request` names as its person's, asked of the chat's process as the request
    /// "model-" and the item's seq.
    private func model(_ request: HTTPRequest, in session: String) throws(SailError) -> HTTPResponse {
        let model = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["model"] as? String ?? ""
        return try logged("model_set", in: session) { ["model": model, "by": person, "request": "model-\($0)"] }
    }

    private func logged(_ type: String, in session: String, _ fields: (Int64) -> [String: any Sendable]) throws(SailError) -> HTTPResponse {
        do {
            let item = try Self.written(type)
            return Self.ok(["schema_version": 1, "seq": try log(in: session) { _, seq in Self.item(item, seq: seq, fields(seq)) }.seq])
        } catch {
            throw .unsendable("\(error)")
        }
    }

    /// What the desk reads of an item it logs.
    private struct Head: Decodable {
        let seq: Int64
        let queued: Bool?
    }

    /// Logs the item `make` makes of chat `session` as it stands and the seq next in it, a new chat
    /// where it holds none, and answers the reads it holds there.
    @discardableResult
    private func log(in session: String, _ make: (Chat, Int64) -> [String: Any]) throws -> Head {
        let head = try state.withLock { state throws -> Head in
            var chat = state.chats[session] ?? Chat()
            var item = make(chat, (chat.items.last?.seq ?? 0) + 1)
            if let now { item["at"] = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(now()) }
            let json = try JSONSerialization.data(withJSONObject: item, options: .sortedKeys)
            let head = try JSONDecoder().decode(Head.self, from: json)
            chat.items.append((head.seq, json))
            state.chats[session] = chat
            return head
        }
        answer { $0.session == session && $0.after < head.seq }
        return head
    }

    /// Answers each held read `picked` picks with what it is owed now: the items after its seq, the
    /// chat's end, its absence or the sign-in's, or, the bound passed, none.
    private func answer(_ picked: (Hold) -> Bool) {
        let answered = state.withLock { state -> [(CheckedContinuation<Result<HTTPResponse, SailError>, Never>, HTTPResponse)] in
            let ids = state.holds.filter { picked($0.value) }.keys
            return ids.compactMap { id in
                state.holds.removeValue(forKey: id).map { hold in
                    (hold.answer, Self.owed(state, hold) ?? Self.empty)
                }
            }
        }
        answered.forEach { $0.0.resume(returning: .success($0.1)) }
    }

    private static func owed(_ state: State, _ hold: Hold) -> HTTPResponse? {
        if state.signedOut { return signedOut }
        guard state.chats[hold.session] != nil else { return notFound }
        return page(state, hold.session, after: hold.after)
    }

    /// The page a read after `after` is answered with now, nil while it would be held.
    private static func page(_ state: State, _ session: String, after: Int64) -> HTTPResponse? {
        guard let chat = state.chats[session] else { return nil }
        let items = chat.items.filter { $0.seq > after }.map(\.json)
        guard !items.isEmpty || chat.ended else { return nil }
        return page(items, ended: chat.ended)
    }

    private static func page(_ items: [Data], ended: Bool) -> HTTPResponse {
        let listed = items.map { String(decoding: $0, as: UTF8.self) }.joined(separator: ",")
        return HTTPResponse(status: 200, body: Data(#"{"ended":\#(ended),"items":[\#(listed)],"schema_version":1}"#.utf8))
    }

    private static let empty = page([], ended: false)

    private static var signedOut: HTTPResponse {
        recorded("refusal-missing-bearer-token")
    }

    /// The server's answer to a read of a chat it does not hold, as its golden has it (of the
    /// golden's chat, whichever is asked).
    private static var notFound: HTTPResponse {
        recorded("refusal-chat-not-found")
    }

    /// The listing at `path`, counted in flight until it answers; held while told
    /// (``holdListings(heedsCancel:of:)``).
    private func listed(_ path: String) async throws(SailError) -> HTTPResponse {
        let held = state.withLock { (state: inout State) -> Bool? in
            state.listingsInFlight += 1
            state.mostListings = max(state.mostListings, state.listingsInFlight)
            guard let listed = state.listed, listed.holding else { return nil }
            let named = path.split(separator: "/").dropLast().last.flatMap { listed.held?.contains(String($0)) }
            return path.hasSuffix("/sessions") && named != false || path.hasSuffix("/workspaces") && named == true ? listed.heedsCancel : nil
        }
        defer { state.withLock { $0.listingsInFlight -= 1 } }
        if let heedsCancel = held { try await holdListing(heedsCancel: heedsCancel) }
        return listing(path) ?? Self.notFound
    }

    /// A listing held until answered or, where it `heedsCancel`, cancelled; cancelled, refused as
    /// one that did not arrive.
    private func holdListing(heedsCancel: Bool) async throws(SailError) {
        let id = state.withLock { state in
            state.nextListing += 1
            return state.nextListing
        }
        if heedsCancel { await heldUntilCancelled(id) } else { await withCheckedContinuation { waiter in state.withLock { $0.heldListings[id] = waiter } } }
        if Task.isCancelled { throw .unreachable("the listing was cancelled") }
    }

    private func heldUntilCancelled(_ id: Int) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                let gone = state.withLock { state in
                    if !state.cancelledListings.contains(id) { state.heldListings[id] = waiter }
                    return state.cancelledListings.contains(id)
                }
                if gone { waiter.resume() }
            }
        } onCancel: {
            state.withLock { state in
                state.cancelledListings.insert(id)
                return state.heldListings.removeValue(forKey: id)
            }?.resume()
        }
    }

    /// The projects listing, harbor's workspaces, or one's sessions, as ``lists(_:owner:failing:titles:)``
    /// says them, each the server's recorded answer with only its names changed; nil for any other
    /// path, or before it says any.
    private func listing(_ path: String) -> HTTPResponse? {
        let (listed, chats) = state.withLock { ($0.listed, $0.chats) }
        guard let listed else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        if parts == ["v1", "projects"] { return Self.recorded("projects") }
        guard parts.count >= 4, parts[0 ... 3] == ["v1", "projects", "harbor", "workspaces"] else { return nil }
        if parts.count == 4 {
            return Self.renamed("workspaces", "workspaces") { rows in
                let owned = rows.first { $0["owner"] != nil } ?? [:]
                return rows.filter { $0["owner"] == nil } + listed.workspaces.map { name in
                    owned.merging(["name": name, "instance": "harbor-\(name)", "owner": listed.owner, "title": listed.titles[name]].compactMapValues { $0 } as [String: Any]) { $1 }
                }
            }
        }
        guard parts.count == 6, parts[5] == "sessions" else { return nil }
        guard !listed.failing.contains(parts[4]) else { return Self.recorded("refusal-not-found-workspace") }
        return Self.renamed("workspace-sessions-chats", "sessions") { rows in
            let live = rows.first { $0["live"] as? Bool == true && $0["state"] as? String == "idle" } ?? [:]
            return chats.filter { $0.value.workspace == parts[4] && !$0.value.ended }.keys.sorted().map { session in
                live.merging(["name": session, "opener": listed.owner] as [String: Any]) { $1 }
            }
        }
    }

    /// The golden `name`'s answer, the rows under `key` made anew by `rows` from its own.
    private static func renamed(_ name: String, _ key: String, _ rows: ([[String: Any]]) -> [[String: Any]]) -> HTTPResponse? {
        guard var body = try? Goldens.object("http/\(name).json")["response"].flatMap({ ($0 as? [String: Any])?["body"] as? [String: Any] }),
              let own = body[key] as? [[String: Any]] else { return recorded(name) }
        body[key] = rows(own)
        return ok(body)
    }

    private static func recorded(_ name: String) -> HTTPResponse {
        guard let exchange = try? Exchange(name) else {
            return ok(["error": ["code": "internal", "message": "\(name) is no golden", "field_errors": [Any]()], "schema_version": 1], status: 500)
        }
        return HTTPResponse(status: exchange.status, body: exchange.body)
    }

    private static func ok(_ body: [String: Any], status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, body: (try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)) ?? Data())
    }

    /// A request's route as the desk reads it: the chat it names and what it asks of it.
    private struct Route {
        enum What {
            case read(after: Int64)
            case send
            case interrupt
            case end
            case open
            case answer(String)
            case mode
            case model
        }

        let session: String
        let what: What

        var call: Call? {
            switch what {
            case .read: nil
            case .send: .send
            case .interrupt: .interrupt
            case .end: .end
            case .open: .open
            case .answer: .answer
            case .mode: .mode
            case .model: .model
            }
        }

        init(_ request: HTTPRequest) throws(SailError) {
            let parts = request.path.split(separator: "?", maxSplits: 1)
            let segments = (parts.first ?? "").split(separator: "/").map(String.init)
            let query = parts.dropFirst().first.map(String.init) ?? ""
            if request.method == .post, segments.count == 6, segments[0] == "v1", segments[1] == "projects", segments[3] == "workspaces", segments[5] == "chats" {
                (session, what) = ("", .open)
                return
            }
            guard segments.count >= 3, segments[0] == "v1", segments[1] == "sessions" else {
                throw .unreachable("ChatDesk answers no \(request.route)")
            }
            switch Array(segments.dropFirst(3)) {
            case ["chat"]:
                let after = query.hasPrefix("after=") ? Int64(query.dropFirst("after=".count)) : nil
                guard let after else { throw .unreachable("ChatDesk reads a chat after a seq: \(request.route)") }
                (session, what) = (segments[2], .read(after: after))
            case ["chat", "messages"]: (session, what) = (segments[2], .send)
            case let tail where tail.count == 3 && tail[0] == "chat" && tail[1] == "requests": (session, what) = (segments[2], .answer(tail[2]))
            case ["chat", "mode"]: (session, what) = (segments[2], .mode)
            case ["chat", "model"]: (session, what) = (segments[2], .model)
            case ["chat:interrupt"]: (session, what) = (segments[2], .interrupt)
            case [] where segments[2].hasSuffix(":end"): (session, what) = (String(segments[2].dropLast(":end".count)), .end)
            default: throw .unreachable("ChatDesk answers no \(request.route)")
            }
        }
    }
}

extension Task where Failure == any Error {
    /// The task's value, the task cancelled when the test awaiting it is: a read the code under
    /// test never answers ends with the test's time limit, never later.
    public var awaited: Success {
        get async throws {
            try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
        }
    }
}

extension Task where Failure == Never {
    /// The task's value, the task cancelled when the test awaiting it is.
    public var awaited: Success {
        get async {
            await withTaskCancellationHandler { await value } onCancel: { cancel() }
        }
    }
}

/// A desk that holds the first call to a path ending in `suffix` until let go, and counts the
/// calls to such a path that reached it. A release that comes before the call is kept, and the
/// held call ends once its task is cancelled, so a test whose order a regression changes fails
/// with its time limit rather than hanging.
public final class HoldingDesk: Transport, Sendable {
    private struct State {
        var arrived = 0
        var released = false
        var held: CheckedContinuation<Void, Never>?
        var watcher: CheckedContinuation<Void, Never>?
    }

    private let desk: ChatDesk
    private let suffix: String
    private let state = Mutex(State())

    public init(_ desk: ChatDesk, holding suffix: String) {
        self.desk = desk
        self.suffix = suffix
    }

    public var arrived: Int {
        state.withLock { $0.arrived }
    }

    /// Returns once the first such call came, held unless let go before it, or once the waiting
    /// task is cancelled, as a test's time limit cancels it, so a call that never comes fails the
    /// test rather than hanging it.
    public func holding() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (watching: CheckedContinuation<Void, Never>) in
                let now = state.withLock { state in
                    let now = state.arrived > 0 || Task.isCancelled
                    if !now { state.watcher = watching }
                    return now
                }
                if now { watching.resume() }
            }
        } onCancel: {
            state.withLock { state in
                defer { state.watcher = nil }
                return state.watcher
            }?.resume()
        }
    }

    /// Lets the held call go, and every such call after it: one that has not come yet is not held.
    public func release() {
        state.withLock { state in
            state.released = true
            defer { state.held = nil }
            return state.held
        }?.resume()
    }

    public func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        if request.path.hasSuffix(suffix) { await held() }
        return try await desk.send(request)
    }

    /// The first such call waits here until let go or until its task is cancelled; a later one,
    /// or one let go before it came, passes at once.
    private func held() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (holding: CheckedContinuation<Void, Never>) in
                let (held, watcher) = state.withLock { state -> (Bool, CheckedContinuation<Void, Never>?) in
                    state.arrived += 1
                    guard state.arrived == 1 else { return (false, nil) }
                    defer { state.watcher = nil }
                    guard !state.released, !Task.isCancelled else { return (false, state.watcher) }
                    state.held = holding
                    return (true, state.watcher)
                }
                watcher?.resume()
                if !held { holding.resume() }
            }
        } onCancel: {
            state.withLock { state in
                defer { state.held = nil }
                return state.held
            }?.resume()
        }
    }

    public func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}
