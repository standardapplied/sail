import AppKit
import Foundation
import QuartzCore
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailShell
import SailTerminal
import SailTerminalView
import SailTerminalWire
import Synchronization

/// The control plane of the drive's runs on the goldens: the sign-in answered as the server answered it in the goldens its
/// `ClientGoldensTest` writes, a step choosing which golden answers a route from then on. The channels' calls are answered by the
/// recorded examples of the wire (``wire``), a channel's first two pages of threads by its recorded two pages, each asked a page of
/// 50, the person as the one the recorded threads are owned by and asked of; a step answers other routes with other recorded
/// examples (``answerWire(_:)``); its one stream is the steps' to write recorded frames to and to end. A thread's terminal and files
/// tickets, and a template's terminal's, carry a ticket of the drive's ``FakeRunnerDoor`` and its address, a terminal's of a sandbox
/// the Cloud's list says is starting refused, and a thread's terminal sessions are those the door
/// holds. A step can put a
/// proxy's 502 in front of one route, or hold a route's answers. A command that names what it makes (`client_id`) is answered under
/// that name, as the server answers it. No other answer is written here.
actor GoldenDesk: Transport {
    static let shared = GoldenDesk()
    static let door = try? FakeRunnerDoor(person: "uday")
    private var answers: [String: HTTPResponse] = [:]
    private var failing: String?
    private(set) var asked: [HTTPRequest] = []
    private var holding: Set<String> = []
    private var heldAnswers: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// The refusal every channels' call is answered with once their session ended, and how many requests were asked before it
    /// ended; nil, none ended.
    private var channelsEnded: (refusal: HTTPResponse, asked: Int)?
    /// The channels' stream open now, which the steps write to; nil, none is.
    private var stream: AsyncThrowingStream<[UInt8], any Error>.Continuation?

    /// The channels' routes and the recorded example of the wire that answers each.
    static let wire: [(route: String, name: String)] = {
        let channel = "/v1/channels/00000000-0000-7000-8000-000000000001", thread = "/v1/threads/00000000-0000-7000-8000-000000000002"
        return [
            ("GET /v1/me", "me"), ("GET \(channel)/threads?limit=50", "channel-threads-first-page"), ("GET \(channel)/threads?before=MzE&limit=50", "channel-threads-next-page"),
            ("GET \(channel)/members", "channel-members"), ("GET \(thread)", "thread"), ("GET \(thread)/messages?limit=50", "thread-messages"),
            ("POST \(thread)/messages", "message-posted"), ("POST \(channel)/threads", "thread-created"),
        ]
    }()

    /// From now on `route` is answered only once ``release(_:)`` names it.
    func hold(_ route: String) {
        holding.insert(route)
    }

    /// Gives `route`'s held answers now, and its later ones at once.
    func release(_ route: String) {
        holding.remove(route)
        heldAnswers.removeValue(forKey: route)?.forEach { $0.resume() }
    }

    init() {
        for exchange in ["health", "passkey-register-start", "passkey-register-finish", "passkey-login-start", "passkey-login-finish", "whoami"].compactMap({ try? Exchange($0) }) {
            answers["\(exchange.method) \(exchange.path)"] = HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
        }
        for (route, name) in Self.wire {
            guard var exchange = try? Exchange(name, in: "wire") else { continue }
            if name == "me" { exchange = (try? exchange.altered(at: ["person"], to: ["id": Self.owner, "name": "Ada Lovelace"])) ?? exchange }
            answers[route] = HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
        }
    }

    /// The person the recorded threads are owned by, and whom their agent asks.
    static let owner = "fde_00000000000000000000000000000001"

    /// From now on a route is answered as a recorded example of the wire says, as `answer` names it.
    func answerWire(_ answer: Step.WireAnswer) throws {
        var exchange = try Exchange(answer.name, in: answer.folder ?? "wire")
        if let upTo = answer.upTo, let page = try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any], let messages = page["messages"] as? [[String: Any]] {
            exchange = try exchange.altered(at: ["messages"], to: messages.filter { ($0["seq"] as? Int ?? 0) <= upTo })
        }
        for (path, times) in answer.repeats ?? [:] {
            let steps = path.split(separator: ".").map { Int($0).map { $0 as any JSONPathStep } ?? String($0) }
            guard let list = Self.value(at: path, in: try JSONSerialization.jsonObject(with: exchange.body)) as? [Any], let first = list.first else { continue }
            exchange = try exchange.altered(at: steps, to: Array(repeating: first, count: times) + list.dropFirst())
        }
        for (field, value) in answer.fields ?? [:] {
            exchange = try exchange.altered(at: [field], to: value)
        }
        for (path, value) in answer.texts ?? [:] {
            exchange = try exchange.altered(at: path.split(separator: ".").map { Int($0).map { $0 as any JSONPathStep } ?? String($0) }, to: value)
        }
        for (path, value) in answer.values ?? [:] {
            exchange = try exchange.altered(at: path.split(separator: ".").map { Int($0).map { $0 as any JSONPathStep } ?? String($0) }, to: value.plain)
        }
        let headers = answer.seq.map { exchange.headers.merging(["seq": String($0)]) { $1 } } ?? exchange.headers
        let body = try answer.body.map { try JSONSerialization.data(withJSONObject: $0.plain) } ?? exchange.body
        answers[answer.route] = HTTPResponse(status: exchange.status, headers: headers, body: body)
    }

    /// What `object` holds at `path`, its keys and its lists' places joined by dots; nil where it holds nothing there.
    private static func value(at path: String, in object: Any) -> Any? {
        path.split(separator: ".").reduce(object as Any?) { held, step in
            if let place = Int(step) { return (held as? [Any]).flatMap { $0.indices.contains(place) ? $0[place] : nil } }
            return (held as? [String: Any])?[String(step)]
        }
    }

    /// `response` under the `client_id` `request` named, where both name one.
    private static func named(_ response: HTTPResponse, as request: HTTPRequest) -> HTTPResponse {
        guard let body = request.body, let asked = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["client_id"],
              var answered = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any], answered["client_id"] != nil else { return response }
        answered["client_id"] = asked
        return HTTPResponse(status: response.status, headers: response.headers, body: (try? JSONSerialization.data(withJSONObject: answered)) ?? response.body)
    }

    /// From now on `route` is answered as the golden `name` was.
    func answer(_ route: String, as name: String) throws {
        let exchange = try Exchange(name)
        answers[route] = HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
    }

    /// From now on the channels' calls (the person, a channel, a thread) are refused as their session ended, the rest answered as
    /// before: the server ended the sign-in the channels' store asks under.
    func endChannelsSession() throws {
        let refusal = try Exchange("refusal-invalid-bearer-token")
        channelsEnded = (HTTPResponse(status: refusal.status, headers: refusal.headers, body: refusal.body), asked.count)
    }

    /// How many of the channels' commands (a post, a new thread, an answer, a stop, a read mark) were asked since their session
    /// ended; nil, none ended.
    func channelsWrittenSinceTheEnd() -> Int? {
        channelsEnded.map { since in asked[since.asked...].count { $0.method == .post && ["/v1/channels/", "/v1/threads/"].contains(where: $0.path.hasPrefix) } }
    }

    /// From now on a proxy answers `route` with a 502 of its own; nil, nothing.
    func fail(_ route: String?) {
        failing = route
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        asked.append(request)
        if holding.contains(request.route) { await withCheckedContinuation { heldAnswers[request.route, default: []].append($0) } }
        if let channelsEnded, request.path == "/v1/me" || ["/v1/channels/", "/v1/threads/"].contains(where: request.path.hasPrefix) { return channelsEnded.refusal }
        guard request.route != failing else { throw SailError.unexpected(route: request.route, status: 502) }
        if request.method == .post, request.path.hasSuffix("/environment/template/terminal:ticket"), let door = Self.door {
            return HTTPResponse(status: 201, headers: [:], body: Self.encoded(Self.threadTicket(request, at: door, in: Self.templatePlace)))
        }
        if request.method == .post, request.path.hasSuffix("/terminal:ticket"), let door = Self.door {
            if starts(String(request.path.dropFirst("/v1/threads/".count).dropLast("/terminal:ticket".count))) { return try Self.startingRefusal() }
            return HTTPResponse(status: 201, headers: [:], body: Self.encoded(Self.threadTicket(request, at: door)))
        }
        if request.method == .get, request.path.hasSuffix("/terminal/sessions"), let door = Self.door {
            return HTTPResponse(status: 200, headers: [:], body: Self.encoded(Self.threadSessions(at: door)))
        }
        if request.method == .post, request.path.hasSuffix("/files:ticket"), let door = Self.door {
            let ticket = door.issue(for: .files(project: Self.threadPlace.project, workspace: Self.threadPlace.workspace))
            return HTTPResponse(
                status: 201, headers: [:], body: Self.encoded(ThreadFilesTicket(ticket: ticket.ticket, address: ticket.address, expiresAt: ticket.expiresAt, place: Self.threadPlace))
            )
        }
        guard let found = answers[request.route] ?? request.route.removingPercentEncoding.flatMap({ answers[$0] }) ?? answers[Self.unnamed(request.route)] else {
            throw .unreachable("no golden answers \(request.route)")
        }
        return request.method == .post ? Self.named(found, as: request) : found
    }

    /// Whether the sandbox of thread `id` is starting, as the Cloud's list now answers it.
    private func starts(_ id: String) -> Bool {
        let body = answers["GET /v1/terminals"].flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
        let listed = (body?["terminals"] as? [[String: Any]])?.first { $0["thread_id"] as? String == id }
        return (listed?["computer"] as? [String: Any])?["state"] as? String == "starting"
    }

    /// A ticket to a starting sandbox refused as the server refuses it (`ThreadComputers.terminal`): a recorded conflict in its words.
    private static func startingRefusal() throws(SailError) -> HTTPResponse {
        guard let refusal = try? Exchange("refusal-computer-start-over-cap", in: "wire").altered(at: ["error", "message"], to: "This thread's computer is starting.") else {
            throw .unreachable("no golden refuses a ticket to a starting sandbox")
        }
        return HTTPResponse(status: refusal.status, headers: refusal.headers, body: refusal.body)
    }

    /// Where the recorded threads' computer is, as the recorded `thread-computer` says it.
    static let threadPlace = ThreadPlace(project: "acme", workspace: "try")

    /// Where a channel's template is, as a template's terminal ticket says it (WIRE.md section 4l).
    static let templatePlace = ThreadPlace(project: "app", workspace: "-tmpl")

    /// A thread's terminal ticket, as the server chooses it: to the session the request names; a new one when it asks to open;
    /// else the person's own newest live shell at the door that no client holds, or a new one; at the door, in the thread's place.
    /// A template's, in the template's `place`, is to the session named or a new one: a save, a discard and a take-over each end
    /// every session in a template, so none is left there to attach to.
    static func threadTicket(_ request: HTTPRequest, at door: FakeRunnerDoor, in place: ThreadPlace = threadPlace) -> ThreadTerminalTicket {
        let asked = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
        let named = asked["session"] as? String
        let free = place == threadPlace ? door.liveSessions(of: "uday").first { $0.agent == nil && $0.attached == 0 }?.name : nil
        let session = asked["open"] as? Bool == true ? nil : named ?? free
        let name = session ?? Place.runnerSessions + UUID().uuidString.prefix(8).lowercased()
        let ticket = door.issue(for: session.map { .attach(session: $0) } ?? .open(project: place.project, workspace: place.workspace))
        return ThreadTerminalTicket(
            ticket: ticket.ticket, address: ticket.address, expiresAt: ticket.expiresAt, session: name, start: session == nil ? .open : .attach, place: place
        )
    }

    /// A thread's terminal sessions as the server lists them for its owner: the computer running, and every live session of theirs
    /// the door holds, newest first, a harness's own sign-in left out.
    static func threadSessions(at door: FakeRunnerDoor) -> ThreadSessions {
        ThreadSessions(computer: .init(state: .known(.running)), sessions: door.liveSessions(of: "uday"))
    }

    /// `listing` as the API writes it: snake-case keys and instants with milliseconds.
    static func encoded(_ listing: some Encodable) -> Data {
        let encoder = JSONEncoder(), instant = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        encoder.dateEncodingStrategy = .custom { date, to in
            var value = to.singleValueContainer()
            try value.encode(instant.format(date))
        }
        return (try? encoder.encode(listing)) ?? Data()
    }

    /// The channels' stream, which the steps write to; any other is refused. A stream opened ends the
    /// one before.
    func open(_ request: HTTPRequest) throws(SailError) -> HTTPStream {
        asked.append(request)
        guard request.path.hasPrefix("/v1/stream") else { throw .unreachable("no golden streams \(request.route)") }
        let (body, writer) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        stream?.finish()
        stream = writer
        return HTTPStream(status: 200, headers: ["content-type": "text/event-stream"], body: body)
    }

    /// `frames` written to the channels' stream open now; false when none is. Frames that hold a `reset` (`reset`) are the last
    /// of their stream: the app stops reading at one and opens another once it has read everything again, so a later frame
    /// written to this one would be heard by nobody. None is open from then until the app opens its next, which the next
    /// frames wait for, as they do after the stream ends.
    func write(_ frames: [[UInt8]], reset: Bool = false) -> Bool {
        guard let stream else { return false }
        for frame in frames { stream.yield(frame) }
        if reset { endStream() }
        return true
    }

    /// The channels' stream ends, as the network dropping it ends it.
    func endStream() {
        stream?.finish()
        stream = nil
    }

    /// From now on channel `id`'s threads are none, its members the recorded channel's: the recorded
    /// first page with no thread and no page after it.
    func answerEmptyChannel(_ id: String) throws {
        let page = try Exchange("channel-threads-first-page", in: "wire"), members = try Exchange("channel-members", in: "wire")
        guard var body = try JSONSerialization.jsonObject(with: page.body) as? [String: Any] else { return }
        body["threads"] = [[String: Any]]()
        body["next"] = nil
        answers["GET /v1/channels/\(id)/threads?limit=50"] = HTTPResponse(status: page.status, headers: page.headers, body: try JSONSerialization.data(withJSONObject: body))
        answers["GET /v1/channels/\(id)/members"] = HTTPResponse(status: members.status, headers: members.headers, body: members.body)
    }

    /// What the newest post to a route ending in `suffix` carried, a fact for each key of its body, sorted: the key and what it
    /// holds ("text Ready.", "mentions codex claude-code"), `client_id` by its key alone; nil where none was posted.
    func sent(to suffix: String) -> [String]? {
        guard let post = asked.last(where: { $0.method == .post && $0.path.hasSuffix(suffix) }) else { return nil }
        let body = post.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return body.map { key, value in
            if key == "client_id" { return key }
            return "\(key) \((value as? [Any]).map { $0.map { "\($0)" }.joined(separator: " ") } ?? "\(value)")"
        }.sorted()
    }

    /// The text of the newest message posted to a thread; nil where none was.
    func posted() -> String? {
        let post = asked.last { $0.method == .post && $0.path.hasSuffix("/messages") }
        return post?.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["text"] as? String
    }

    /// How many times each of `routes` was asked, one that names what it does in its query counted under the route without it.
    func counts(of routes: [String]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: routes.map { route in (route, asked.count { $0.route == route || Self.unnamed($0.route) == route }) })
    }

    /// `route` without the `client_id` its query names, where that is all its query: a command with no body names what it does
    /// there (a queued agent's removal), under an id of its own each time, and a step answers and counts it by its route alone.
    static func unnamed(_ route: String) -> String {
        guard let query = route.range(of: "?client_id="), !route[query.upperBound...].contains("&") else { return route }
        return String(route[..<query.lowerBound])
    }
}

/// The steps every run shares, on the desk and on the window: a route answered by a golden, held, let go or failed by a proxy; the
/// window's size; a button pressed; a sheet answered; the window or the screen shot in both looks. And how the
/// drive clicks, waits and shoots.
extension Driver {
    func performDesk(_ step: Step) async -> (Bool, String)? {
        if let pair = step.golden {
            guard pair.count == 2 else { return (false, "golden takes a route and a golden's name") }
            do {
                try await GoldenDesk.shared.answer(pair[0], as: pair[1])
                return (true, "")
            } catch {
                return (false, "\(pair[1]): \(error)")
            }
        }
        if let route = step.holdAnswers {
            await GoldenDesk.shared.hold(route)
            return (true, "")
        }
        if let route = step.releaseAnswers {
            await GoldenDesk.shared.release(route)
            return (true, "")
        }
        if let id = step.loaderWatched {
            LoaderLog.shared.watch(id)
            return (true, "")
        }
        if let pair = step.loaderIs, pair.count == 2 {
            let stands = { LoaderLog.shared.standing[pair[0]].map { "\($0)" } ?? "gone" }
            let held = await waitUntil(step.seconds ?? 5) { stands() == pair[1] }
            return (held, "loader \(pair[0]) stands \(stands()); \(pair[1]) wanted")
        }
        if let pair = step.loaderShown, pair.count == 2, let wanted = Int(pair[1]) {
            let shown = LoaderLog.shared.shown[pair[0]] ?? 0
            return (shown == wanted, "loader \(pair[0]) showed \(shown) times since it was watched; \(wanted) wanted")
        }
        if let route = step.proxyFails {
            await GoldenDesk.shared.fail(route.isEmpty ? nil : route)
            return (true, "")
        }
        if let size = step.window ?? (step.leastWindow == true ? [Double(ShellApp.least.width), Double(ShellApp.least.height)] : nil), size.count == 2 {
            return resized(to: size)
        }
        if let title = step.clickButton {
            return await clickButton(title)
        }
        if let answer = step.sheet {
            return await sheet(answer, asking: step.asking, within: step.seconds ?? 5)
        }
        if let name = step.shot {
            return await framesInBothLooks(name) { file in await self.capture(.window(self.front.windowNumber), to: file) }
        }
        if let name = step.shotScreen {
            return await framesInBothLooks(name) { file in await self.capture(.screen, to: file) }
        }
        return nil
    }

    /// The window's frame made `size`, its top left kept: what it reached, and, where it fell short, the least each part of the
    /// window asks and the screen it is on.
    private func resized(to size: [Double]) -> (Bool, String) {
        let frame = shell.window.frame
        shell.window.setFrame(NSRect(x: frame.minX, y: frame.maxY - size[1], width: size[0], height: size[1]), display: true)
        shell.window.contentView?.layoutSubtreeIfNeeded()
        let now = shell.window.frame.size
        let wanted = [size[0], min(size[1], Double(shell.window.screen?.visibleFrame.height ?? 0))]
        let reached = abs(Double(now.width) - wanted[0]) < 0.5 && abs(Double(now.height) - wanted[1]) < 0.5
        let parts: [(String, NSView)] = [("the welcome", shell.welcome), ("Channels", shell.channels)]
        let least = parts.map { "\($0.0) \($0.1.fittingSize.width) × \($0.1.fittingSize.height)" }.joined(separator: ", ")
        let short = wanted == size ? "" : "; the screen leaves \(wanted[1]) of the \(size[1]) high, so the window takes all it leaves"
        let screen = shell.window.screen.map { "the screen \($0.frame), leaving \($0.visibleFrame)" } ?? "the window has no screen"
        return (reached, "the window is \(now.width) × \(now.height)" + short + (reached ? "" : "; the least each part asks: " + least + "; " + screen))
    }

    /// Presses the button titled `title` shown in the window's content (``press(_:named:within:)``); a sidebar head's `+`, shown
    /// only under the pointer, with the pointer put over its row first.
    private func clickButton(_ title: String) async -> (Bool, String) {
        guard let content = shell.window.contentView else { return (false, "the window has no content") }
        content.layoutSubtreeIfNeeded()
        let titled = Self.views(in: content).compactMap { $0 as? NSButton }.filter { $0.title == title }
        let row = titled.first { $0.superview is HeadCell && $0.superview?.isHiddenOrHasHiddenAncestor == false }?.superview?.superview
        row.map { Hover.put(over: $0, true) }
        defer { row.map { Hover.put(over: $0, false) } }
        if let button = titled.first(where: { !$0.isHiddenOrHasHiddenAncestor }) {
            return await press(button, named: title)
        }
        return pressEmpty(title, in: content)
    }

    /// Presses, as VoiceOver does, the button titled `title` of an empty state shown in `content` (``EmptyState``, the kit's,
    /// which AppKit's views do not hold).
    func pressEmpty(_ title: String, in content: NSView) -> (Bool, String) {
        let shown = Self.views(in: content).compactMap { $0 as? EmptyState }.filter { !$0.isHiddenOrHasHiddenAncestor && $0.action?.title == title }
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        guard let state = shown.first, let element = ShellIDs.element(SailControls.Kit.EmptyAction.identifier, in: state) else { return (false, "no \(title) shown") }
        return element.accessibilityPerformPress?() == true ? (true, "pressed \(title)") : (false, "\(title) could not be pressed")
    }

    /// Answers the sheet the window shows: its button named `answer`; or, for "none", no sheet comes.
    private func sheet(_ answer: String, asking: String?, within seconds: Double) async -> (Bool, String) {
        let asked = await waitUntil(answer == "none" ? 1 : seconds) { self.front.attachedSheet != nil }
        if answer == "none" { return (!asked, asked ? "a sheet asked" : "no sheet asked") }
        guard asked, let sheet = front.attachedSheet else { return (false, "no sheet asked") }
        let words = Self.texts(sheet.contentView).joined(separator: " ")
        if let asking, !words.contains(asking) { return (false, "the sheet says '\(words)', not '\(asking)'") }
        guard let button = Self.button(answer, in: sheet.contentView) else { return (false, "the sheet has no \(answer): '\(words)'") }
        button.performClick(nil)
        let gone = await waitUntil(5) { sheet.sheetParent == nil }
        return (gone, "the sheet said '\(words)'; \(answer)")
    }

    static func texts(_ view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
    }

    /// What a step that only makes pictures says when none is asked for.
    static let noFrame = (true, "no frame: passing steps save none")

    /// ``inBothLooks(_:_:)`` when every frame is asked for; otherwise it takes nothing and switches
    /// no look, for a step that has no use for a look but its picture.
    func framesInBothLooks(_ name: String, _ take: (URL) async -> Void) async -> (Bool, String) {
        guard Shot.everyFrame else { return Self.noFrame }
        return await inBothLooks(name, take)
    }

    /// Removes the shot `file` once its step judged it well, unless every frame is asked for: a
    /// shot read for a judgement stays only to show a failure.
    func discardIfPassed(_ file: URL, passed: Bool) {
        guard passed, !Shot.everyFrame else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// `take` in the light look, then the dark, each switched while the app runs and taken once the
    /// window, the terminal shown among it, has been drawn in it; the look the system gives comes
    /// back after. Fails when the terminal shown did not draw a look, or, with every frame asked for,
    /// when a file is missing or empty.
    func inBothLooks(_ name: String, _ take: (URL) async -> Void) async -> (Bool, String) {
        let folder = out.deletingLastPathComponent().appending(path: "window")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var taken: [String] = []
        var undrawn: [String] = []
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let drawn = await setLook(appearance)
            if !drawn { undrawn.append(look) }
            await drawnAndCommitted()
            await onTheCursorsVisiblePhase()
            // kit-rtl shoots kit's steps again: its frames are named apart, not over kit's.
            let direction = NSApp.userInterfaceLayoutDirection == .rightToLeft ? "-rtl" : ""
            let file = folder.appending(path: "\(name)\(direction)-\(look).png")
            await take(file)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            taken.append(Shot.everyFrame ? "\(file.lastPathComponent) \(size) bytes" : "\(look) drawn")
        }
        _ = await setLook(nil)
        await drawnAndCommitted()
        let said = taken.joined(separator: ", ") + (undrawn.isEmpty ? "" : "; the terminal shown did not draw the \(undrawn.joined(separator: " or ")) look")
        return (undrawn.isEmpty && taken.allSatisfy { !$0.hasSuffix(" 0 bytes") }, said)
    }

    /// Sets the app's appearance (nil: the system's again), as the system's changing sets it; true
    /// once the shell took its look and the terminal shown drew a frame in that look's palette,
    /// within 5 s.
    func setLook(_ appearance: NSAppearance.Name?) async -> Bool {
        NSApp.appearance = appearance.flatMap { NSAppearance(named: $0) }
        return await waitUntil(5) {
            let look = Look.of(NSApp.effectiveAppearance)
            return self.shell.look == look && (self.shownPane?.terminal.lastFrame.map { $0.colors.background == look.palette.background } ?? true)
        }
    }

    /// The terminal pane a person sees now, nil while none shows.
    private var shownPane: TerminalPane? {
        pane.flatMap { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor ? $0 : nil }
    }

    /// Returns once the window has drawn what it owes and that drawing is committed to the window
    /// server (the transaction's completion), at most 2 s: the fact a shot of the screen waits on.
    func drawnAndCommitted(_ window: NSWindow? = nil) async {
        (window ?? shell.window).displayIfNeeded()
        let committed = Mutex(false)
        CATransaction.begin()
        CATransaction.setCompletionBlock { committed.withLock { $0 = true } }
        CATransaction.commit()
        _ = await waitUntil(2) { committed.withLock { $0 } }
    }

    /// Returns just after the shown terminal's cursor was drawn shown, at the start of its visible
    /// phase, so a shot shows what a person mostly sees; at once when no terminal shows or its
    /// cursor does not blink.
    private func onTheCursorsVisiblePhase() async {
        guard let view = shownPane?.terminal, view.isBlinking else { return }
        _ = await waitUntil(2) { !view.cursorOn }
        let hidden = Self.committed(view)
        _ = await waitUntil(2) { view.cursorOn && Self.committed(view) > hidden }
    }

    /// How many frames `view` has committed, as its drawing state says.
    static func committed(_ view: TerminalView?) -> Int {
        guard let state = view?.drawingState, let found = state.range(of: "committed ") else { return 0 }
        return Int(state[found.upperBound...].prefix { $0.isNumber }) ?? 0
    }

    /// A shot of `kind` into `file` (``Shot``); screencapture's own error, if any, is printed.
    func capture(_ kind: Shot.Kind, to file: URL) async {
        await Shot.begin(kind, to: file)?.taken()
    }

    /// A click on row `id` of `list` once the row is where a person would click it, 24 pt in from its leading edge in the list's
    /// direction, clear of the actions at its end: its point, taken with the window laid out (``clickPoint(_:in:)``), reaches the
    /// list.
    func clickRow(_ id: String, in list: SailList) async -> Bool {
        await clickWhenReached {
            guard let row = Self.row(id, in: list) else { return nil }
            let rect = list.rect(ofRow: row)
            return (list, NSPoint(x: list.userInterfaceLayoutDirection == .rightToLeft ? rect.maxX - 24 : rect.minX + 24, y: rect.minY + min(rect.height, 52) / 2))
        }
    }

    /// Clicks the view and the point in it that `target` names, once a click there reaches that
    /// view (a row just made again may not be laid out or hit yet), and where `target` names as the
    /// app takes the click (``click(modifiers:count:on:)``).
    func clickWhenReached(_ target: @escaping @MainActor () -> (view: NSView, point: NSPoint)?) async -> Bool {
        let reachable = await waitUntil(5) {
            guard let reached = target() else { return false }
            return reached.view.window?.contentView?.superview?.hitTest(clickPoint(reached.point, in: reached.view))?.isDescendant(of: reached.view) == true
        }
        return await reachable ? click(on: target) : false
    }

    private static func row(_ id: String, in list: SailList) -> Int? {
        list.entries.firstIndex { entry in
            guard case let .item(item) = entry else { return false }
            return item.id == id
        }
    }

    /// Row `id`'s ⋯ in `list` as shown now, the one whose menu holds `title`.
    static func more(_ id: String, holding title: String? = nil, in list: SailList) -> SailButton? {
        guard let row = row(id, in: list), let view = list.rowView(atRow: row, makeIfNecessary: false) else { return nil }
        view.layoutSubtreeIfNeeded()
        return views(in: view).compactMap { $0 as? SailButton }.first { button in
            guard let menu = button.menu, !button.isHiddenOrHasHiddenAncestor else { return false }
            return title.map { title in menu.items.contains { $0.title == title } } ?? true
        }
    }

    /// `count` clicks at `point` in `view` as a person makes them (``click(modifiers:count:on:)``).
    func click(_ view: NSView, at point: NSPoint, modifiers: NSEvent.ModifierFlags = [], count: Int = 1) async -> Bool {
        await click(modifiers: modifiers, count: count) { (view, point) }
    }

    /// A click on the middle of `view`, read once its window is laid out
    /// (``click(modifiers:count:on:)``): a view made this turn has no size until then, so its
    /// middle read before is its corner. CI's drive clicked a toast's Close so, two steps after the
    /// toast was raised: the click fell on the corner of the button's frame, outside its box, the
    /// toast took it as its own, and the toast stayed.
    func click(_ view: NSView) async -> Bool {
        await click { (view, NSPoint(x: view.bounds.midX, y: view.bounds.midY)) }
    }

    /// `count` clicks on the view and the point in it that `target` names, numbered as a person's
    /// double-click numbers them, each returning once the app has taken its mouse-down. Before
    /// macOS 27 `target` is asked once, its window laid out first, and each mouse-down is sent
    /// there straight through the app with its mouse-up queued behind it, so the view's own
    /// tracking takes both and the click is over before the step goes on, as CI's runner
    /// (macOS 15) has always driven it. On macOS 27 the
    /// window holds a mouse-down sent straight to it for its gesture recognizers: the click chooses
    /// nothing, and the held mouse-down later reaches a table's drag tracking, which waits for ever
    /// for its mouse-up. There each click is queued behind what the app already has, as a person's
    /// arrives (``queued(_:modifiers:on:meanwhile:)``). Given `meanwhile`, the last click's mouse-up
    /// waits for it: it runs once the view has the mouse-down, inside its own tracking, as an answer
    /// lands between a person's press and release. That click is queued on every OS: sent straight
    /// from the drive, itself a job of the main queue, the view's tracking would run inside that job,
    /// where the main queue `meanwhile` runs on is never served, and wait for ever for its mouse-up
    /// (CI's drive on macOS 15 hung so).
    func click(
        modifiers: NSEvent.ModifierFlags = [], count: Int = 1, on target: @escaping @MainActor () -> (view: NSView, point: NSPoint)?,
        meanwhile: (@MainActor () async -> Void)? = nil
    ) async -> Bool {
        let clicks = max(1, count)
        if #available(macOS 27, *) {
            for number in 1 ... clicks {
                guard await queued(number, modifiers: modifiers, on: target, meanwhile: number == clicks ? meanwhile : nil) else { return false }
            }
            return true
        }
        target()?.view.window?.layoutIfNeeded()
        guard let (view, point) = target(), let window = view.window else { return false }
        let location = clickPoint(point, in: view)
        for number in 1 ... clicks {
            if number == clicks, let meanwhile { return await queued(number, modifiers: modifiers, on: target, meanwhile: meanwhile) }
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: number, pressure: type == .leftMouseDown ? 1 : 0
                )
            }
            guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return false }
            NSApp.postEvent(up, atStart: false)
            NSApp.sendEvent(down)
            await Task.yield()
        }
        return true
    }

    /// A click queued behind what the app already has. What was queued before it (a list's fresh
    /// answer) may have remade or moved its row by the time the app comes to it, and may have left
    /// the window's layout owed, so a view found then can be one the next layout throws away (the
    /// row's ⋯ just after a relist, whose click then opened nothing). So what is queued is a mark
    /// of the drive's own, not the mouse-down: as the app takes the mark off the queue the window is
    /// laid out first, then `target` asked again, and the mouse-down is put first in the queue where
    /// `target` names then, a second mark behind it, as a person's click lands on what is under the
    /// pointer as it arrives; named nowhere, the click lands where it was queued, in the laid-out
    /// window, as a pointer left there. The mouse-up is queued first as the mouse-down passes the
    /// drive's watch, or, where another's watch stopped the mouse-down before the drive's saw it,
    /// as the second mark arrives, so a mouse-down is never left without its mouse-up, which a
    /// table's drag tracking would wait on for ever. It returns once the app is past the second
    /// mark, back in its default mode, and the mouse-up is queued, at most 5 s later. A click given
    /// up with its mouse-down queued and not yet past the drive's watch gets its mouse-up queued behind it.
    ///
    /// The marks are what tell the drive the app took the click, not a watch on the mouse-down: the
    /// app runs its local event monitors in an order that differs from launch to launch, and a menu's
    /// swallows the click outside it that dismisses it. CI's drive learned of its mouse-down from its
    /// own monitor alone, and on the launches where the menu's ran first it waited 5 s for a click
    /// the app had taken and failed the step. No monitor of the app's stops a mark.
    private func queued(
        _ number: Int, modifiers: NSEvent.ModifierFlags, on target: @escaping @MainActor () -> (view: NSView, point: NSPoint)?, meanwhile: (@MainActor () async -> Void)?
    ) async -> Bool {
        let id = Self.nextClick()
        func place() -> (window: Int, location: NSPoint)? {
            guard let (view, point) = target(), let window = view.window else { return nil }
            return (window.windowNumber, clickPoint(point, in: view))
        }
        func event(_ type: NSEvent.EventType, at place: (window: Int, location: NSPoint)) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: place.location, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: place.window, context: nil, eventNumber: id, clickCount: number, pressure: type == .leftMouseDown ? 1 : 0
            )
        }
        func mark(_ stage: ClickMark) -> NSEvent? {
            NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0, context: nil, subtype: ClickMark.subtype, data1: id, data2: stage.rawValue
            )
        }
        guard let queuedAt = place(), let arrives = mark(.arrives), let past = mark(.past) else { return false }
        var up: NSEvent?, arrived = false, seen = false, upQueued = false, taken = false
        func release() {
            guard let mouseUp = up else { return }
            up = nil
            Self.mouseUp(mouseUp, after: meanwhile, atStart: true) { upQueued = true }
        }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.applicationDefined, .leftMouseDown]) { got in
            if got.type == .leftMouseDown {
                guard got.eventNumber == id else { return got }
                seen = true
                release()
                return got
            }
            guard got.subtype.rawValue == ClickMark.subtype, got.data1 == id else { return got }
            if got.data2 == ClickMark.past.rawValue {
                release()
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) { taken = true }
                CFRunLoopWakeUp(CFRunLoopGetMain())
                return nil
            }
            NSApp.window(withWindowNumber: queuedAt.window)?.layoutIfNeeded()
            let at = place() ?? queuedAt
            guard let down = event(.leftMouseDown, at: at), let mouseUp = event(.leftMouseUp, at: at) else { return nil }
            arrived = true
            up = mouseUp
            NSApp.postEvent(past, atStart: true)
            NSApp.postEvent(down, atStart: true)
            return nil
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        NSApp.postEvent(arrives, atStart: false)
        let took = await waitUntil(5) { taken && upQueued }
        if !took, let mouseUp = up {
            up = nil
            NSApp.postEvent(mouseUp, atStart: false)
        }
        let watched = seen ? "" : ", its mouse-down stopped by another's watch before the drive's"
        lastClick = took ? "taken" + watched
            : !arrived ? "never reached in the queue"
            : taken ? "taken" + watched + ", its mouse-up not queued yet"
            : "reached in the queue" + watched + ", the app not past it and back in its default mode since"
        return took
    }

    /// A click's mouse-up queued now, or, given `meanwhile`, once that has run: inside the view's
    /// own tracking of the mouse-down, which waits for its mouse-up. `then` is told once it is queued.
    private static func mouseUp(_ up: NSEvent, after meanwhile: (@MainActor () async -> Void)?, atStart: Bool, then: @escaping @MainActor () -> Void) {
        guard let meanwhile else {
            NSApp.postEvent(up, atStart: atStart)
            return then()
        }
        Task { @MainActor in
            await meanwhile()
            NSApp.postEvent(up, atStart: atStart)
            then()
        }
    }

    /// The drive's marks in the app's event queue either side of a queued click's mouse-down (``queued(_:modifiers:on:meanwhile:)``):
    /// application-defined events of one subtype, the click's number in `data1` and which mark in `data2`.
    private enum ClickMark: Int {
        case arrives, past

        static let subtype: Int16 = 0x5A1
    }

    /// A click's own event number, shared by its mouse-down and mouse-up as a person's are.
    static func nextClick() -> Int {
        clicks += 1
        return clicks
    }

    private static var clicks = 0

    func waitUntilAsync(_ seconds: Double, _ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(failedSoFar ? min(seconds, Self.afterAFailure) : seconds)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}
