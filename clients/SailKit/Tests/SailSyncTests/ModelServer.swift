#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport

struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

struct Message {
    var author: String
    var clientID: String?
    var text: String
    var event = 0
    var kind = "text"
    var turn: String?
    var clipped = false
    /// An `ask`: the request it was made under, and where it stands. An `answer`: the seq of the ask it answers and what it decided.
    var request: String?
    var state = AskState.open
    var answers: Int?
}

enum AskState: Equatable {
    case open
    case answered(by: Int, decision: String)
    case withdrawn(String)
}

struct Chat {
    let channel: String
    let restricted: Bool
    var title: String
    var messages: [Message]
    var activity = 0
    var read = 0
    var joined = false
    var removed = false
    var agent = false
    var turns = 0
    var open: String?
    var words: [String] = []
    /// The server restarted and no longer holds the turn's words: a read of the thread has none, and the turn is being closed.
    var wordsLost = false
}

struct Entry {
    let id: Int
    let bytes: [UInt8]
}

/// A server played from WIRE.md alone, for one person (Ada) and one other (Bob): one cursor for
/// everything, a log of what Ada may see, answers true at the cursor they are asked at, a thread of
/// the channel seen whole or not at all, a restricted thread seen from the event that adds her.
final class ModelServer {
    static let channels = ["c1", "c2", "c3"]
    static let names = ["t1", "t2", "t3", "t4", "t5", "t6"]
    static let page = 3
    static let at = "2026-11-11T09:00:00.656Z"

    let id: String
    var head: Int
    var present = Dictionary(uniqueKeysWithValues: ModelServer.channels.map { ($0, true) })
    var channelNames = Dictionary(uniqueKeysWithValues: ModelServer.channels.map { ($0, $0) })
    var chats: [String: Chat] = [:]
    var log: [Entry] = []
    var stored: [String: (thread: String, seq: Int, event: Int)] = [:]
    var received = 0
    var left = Dictionary(uniqueKeysWithValues: ModelServer.channels.map { ($0, false) })
    var floor = 0
    /// The cursor each channel's read mark of the person stands at.
    var marks: [String: Int] = [:]

    init(id: String, head: Int) {
        self.id = id
        self.head = head
    }

    func visible(_ name: String) -> Bool {
        guard let chat = chats[name] else { return false }
        return present[chat.channel] == true && !chat.removed && (!chat.restricted || chat.joined)
    }

    func unread(_ name: String) -> Bool {
        chats[name].map { $0.messages.count > $0.read } ?? false
    }

    func channelUnread(_ channel: String) -> Bool {
        chats.keys.contains { chats[$0]?.channel == channel && visible($0) && unread($0) }
    }

    private func tick() -> Int {
        head += 1
        return head
    }

    private func publish(_ type: String, channel: String, thread: String? = nil, object: [String: Any], tells: Bool = true) -> Int {
        let id = tick()
        if tells { log.append(Entry(id: id, bytes: Wire.change(id, type, channel: channel, thread: thread, object: object))) }
        return id
    }

    func channelObject(_ channel: String, personal: Bool, marking: Bool = false) -> [String: Any] {
        var object: [String: Any] = ["id": channel, "name": channelNames[channel] ?? channel, "agents_paused": false]
        if personal { object["unread"] = channelUnread(channel) }
        if marking { object["read_up_to"] = marks[channel] ?? 0 }
        return object
    }

    func messageObject(_ name: String, _ seq: Int) -> [String: Any] {
        let message = chats[name]?.messages[seq - 1]
        var object: [String: Any] = [
            "id": "\(name).\(seq)", "thread_id": name, "seq": seq, "author": message?.author ?? bob, "at": Self.at, "kind": message?.kind ?? "text",
        ]
        switch message?.kind {
        case "steps": object["steps"] = ["count": 1, "seconds": 0]
        case "ask": object["ask"] = askObject(name, seq)
        case "answer": object["answer"] = ["ask": "\(name).\(message?.answers ?? 0)", "decision": message?.request ?? "allow"]
        default: object["text"] = message?.text ?? ""
        }
        if message?.clipped == true { object["clipped"] = true }
        object["client_id"] = message?.clientID
        object["turn_id"] = message?.turn
        object["event"] = message?.event ?? 0
        return object
    }

    /// The ask as 4c says it: to the thread's owner, the request the chat's own item gives, and open, answered or withdrawn.
    private func askObject(_ name: String, _ seq: Int) -> [String: Any] {
        guard let message = chats[name]?.messages[seq - 1] else { return [:] }
        let request = message.request ?? "r-\(seq)"
        var ask: [String: Any] = [
            "to": bob, "request_id": request, "question": "May I? (\(seq))", "options": ["allow", "allow_always", "deny"],
            "request": ["type": "permission", "id": request, "kind": "command", "words": "May I? (\(seq))", "always": [Any](), "clipped": false, "detail": ["type": "command", "line": "ls", "background": false, "clipped": false]] as [String: Any],
        ]
        switch message.state {
        case .open: break
        case let .answered(answer, decision): ask["answered"] = ["by": bob, "decision": decision, "answer": "\(name).\(answer)"]
        case let .withdrawn(why): ask["withdrawn"] = why
        }
        return ask
    }

    func threadObject(_ name: String, personal: Bool, saying: Bool = false, reading: Bool = false) -> [String: Any] {
        guard let chat = chats[name] else { return [:] }
        let last = chat.messages.last
        let lastText = chat.messages.last { !["steps", "ask", "answer"].contains($0.kind) }?.text ?? ""
        var object: [String: Any] = [
            "id": name, "channel_id": chat.channel, "title": chat.title, "visibility": chat.restricted ? "restricted" : "channel", "owner": bob,
            "participants": chat.restricted ? [bob, ada] : [bob], "activity": chat.activity, "created_at": Self.at,
            "computer": ["kind": "none", "state": "none"],
            "last": ["seq": chat.messages.count, "author": last?.author ?? bob, "text": String(lastText.prefix(280)), "at": Self.at],
        ]
        if personal { object["last_read_seq"] = chat.read }
        if saying { object["channel"] = ["id": chat.channel, "unread": channelUnread(chat.channel)] }
        if let open = chat.open {
            var turn: [String: Any] = ["turn_id": open, "agent": "codex", "since": Self.at]
            if reading, !chat.wordsLost { turn["words"] = chat.words.joined(); turn["next_index"] = chat.words.count }
            object["turn"] = turn
        }
        if chat.agent { object["agent"] = ["id": "codex", "for_person": bob, "direct": "participants", "direct_effective": "owner"] }
        return object
    }


    func bobStarts(_ name: String, in channel: String, restricted: Bool, agent: Bool = false) {
        guard chats[name] == nil, present[channel] == true else { return }
        chats[name] = Chat(channel: channel, restricted: restricted, title: "T", messages: [Message(author: bob, clientID: nil, text: "\(name).1")], agent: agent)
        let tells = !restricted
        _ = publish("thread.added", channel: channel, thread: name, object: threadObject(name, personal: false), tells: tells)
        chats[name]?.messages[0].event = head + 1
        let event = publish("message.added", channel: channel, thread: name, object: messageObject(name, 1), tells: tells)
        chats[name]?.activity = event
    }

    func bobPosts(_ name: String) {
        guard visibleOrHidden(name), var chat = chats[name] else { return }
        let seq = chat.messages.count + 1
        chat.messages.append(Message(author: bob, clientID: nil, text: "\(name).\(seq)"))
        chats[name] = chat
        chats[name]?.messages[seq - 1].event = head + 1
        let event = publish("message.added", channel: chat.channel, thread: name, object: messageObject(name, seq), tells: visible(name))
        chats[name]?.activity = event
    }

    private func visibleOrHidden(_ name: String) -> Bool {
        chats[name].map { !$0.removed && present[$0.channel] == true } ?? false
    }

    func join(_ name: String) {
        guard let chat = chats[name], chat.restricted, !chat.joined, visibleOrHidden(name) else { return }
        chats[name]?.joined = true
        chats[name]?.read = 0
        let event = publish("thread.added", channel: chat.channel, thread: name, object: [:], tells: false)
        chats[name]?.activity = event
        log.append(Entry(id: event, bytes: Wire.change(event, "thread.added", channel: chat.channel, thread: name, object: threadObject(name, personal: true))))
    }

    func rename(_ name: String, _ title: String) {
        guard visibleOrHidden(name), let chat = chats[name] else { return }
        chats[name]?.title = title
        _ = publish("thread.changed", channel: chat.channel, thread: name, object: threadObject(name, personal: false), tells: visible(name))
    }

    func remove(_ name: String) {
        guard visibleOrHidden(name), let chat = chats[name] else { return }
        let tells = visible(name)
        chats[name]?.removed = true
        let object = threadObject(name, personal: chat.restricted, saying: chat.restricted)
        _ = publish("thread.removed", channel: chat.channel, thread: name, object: object, tells: tells)
    }

    func readElsewhere(_ name: String, through seq: Int) {
        guard visible(name), let chat = chats[name] else { return }
        chats[name]?.read = max(chat.read, min(seq, chat.messages.count))
        _ = publish("thread.read", channel: chat.channel, thread: name, object: threadObject(name, personal: true, saying: true))
    }

    func readChannelElsewhere(_ channel: String) {
        guard present[channel] == true else { return }
        readAll(in: channel, onlyVisible: true)
        marks[channel] = max(marks[channel] ?? 0, head + 1)
        _ = publish("channel.changed", channel: channel, object: channelObject(channel, personal: true, marking: true))
    }

    func toggleAgent(_ name: String) {
        guard visibleOrHidden(name), let chat = chats[name], chat.open == nil else { return }
        chats[name]?.agent.toggle()
        _ = publish("thread.changed", channel: chat.channel, thread: name, object: threadObject(name, personal: false), tells: visible(name))
    }

    /// The server forgets the words of the turn that is open (it restarted): the turn is then being closed.
    func forgetWords(_ name: String) {
        guard chats[name]?.open != nil else { return }
        chats[name]?.wordsLost = true
    }

    func startTurn(_ name: String) {
        guard visibleOrHidden(name), var chat = chats[name], chat.agent, chat.open == nil else { return }
        chat.turns += 1
        chat.open = "\(name).turn\(chat.turns)"
        chat.words = []
        chat.wordsLost = false
        chats[name] = chat
        _ = publish("thread.changed", channel: chat.channel, thread: name, object: threadObject(name, personal: false), tells: visible(name))
    }

    /// What the agent says next: the `words` frame to send, or nil when there is no turn open.
    func say(_ name: String, _ text: String) -> [UInt8]? {
        guard var chat = chats[name], let open = chat.open else { return nil }
        let index = chat.words.count
        chat.words.append(text)
        chats[name] = chat
        return Wire.sse("words", ["schema_version": 1, "thread_id": name, "agent": "codex", "turn_id": open, "index": index, "text": text])
    }

    /// The agent asks the owner while its turn goes on: one `ask` message carrying the turn's id, which does not end the turn.
    func ask(_ name: String, again asksAgain: Bool = false) {
        guard let chat = chats[name], let open = chat.open else { return }
        let again = asksAgain ? chat.messages.last { $0.kind == "ask" && $0.turn == open && $0.state == .open }?.request : nil
        if let again { withdrawAsks(in: name, under: again, why: "The agent asked again.") }
        append(Message(author: "codex", clientID: nil, text: "", kind: "ask", turn: open, request: again ?? "r-\(chat.messages.count + 1)"), to: name, tells: visible(name))
    }

    /// The owner answers the ask that is open, if one is: `message.added` for the `answer`, then `message.changed` for the ask, now answered.
    func bobAnswers(_ name: String, deciding decision: String) {
        guard let chat = chats[name], let seq = chat.messages.lastIndex(where: { $0.kind == "ask" && $0.state == .open }) else { return }
        append(Message(author: bob, clientID: "ans-\(name).\(chat.messages.count + 1)", text: "", kind: "answer", request: decision, answers: seq + 1), to: name, tells: visible(name), keepsClientID: true)
        chats[name]?.messages[seq].state = .answered(by: chat.messages.count + 1, decision: decision)
        _ = publish("message.changed", channel: chat.channel, thread: name, object: messageObject(name, seq + 1), tells: visible(name))
    }

    private func withdrawAsks(in name: String, under request: String? = nil, why: String) {
        guard let chat = chats[name] else { return }
        for seq in chat.messages.indices where chat.messages[seq].kind == "ask" && chat.messages[seq].state == .open && (request == nil || chat.messages[seq].request == request) {
            chats[name]?.messages[seq].state = .withdrawn(why)
            _ = publish("message.changed", channel: chat.channel, thread: name, object: messageObject(name, seq + 1), tells: visible(name))
        }
    }

    /// A turn ends as 4b says: the text of what was said, the steps, a note, then the thread with no turn.
    func endTurn(_ name: String, steps: Bool, note: Bool) {
        guard let chat = chats[name], let open = chat.open else { return }
        let tells = visible(name)
        withdrawAsks(in: name, why: "The turn ended.")
        if !chat.words.isEmpty { append(Message(author: "codex", clientID: nil, text: chat.words.joined(), turn: open, clipped: chat.words.count > 64), to: name, tells: tells) }
        if steps { append(Message(author: "codex", clientID: nil, text: "", kind: "steps", turn: open), to: name, tells: tells) }
        if note { append(Message(author: "codex", clientID: nil, text: "The turn was cut.", kind: "note", turn: open), to: name, tells: tells) }
        chats[name]?.open = nil
        chats[name]?.words = []
        chats[name]?.wordsLost = false
        _ = publish("thread.changed", channel: chat.channel, thread: name, object: threadObject(name, personal: false), tells: tells)
    }

    private func append(_ message: Message, to name: String, tells: Bool, keepsClientID: Bool = false) {
        guard var chat = chats[name] else { return }
        let seq = chat.messages.count + 1
        var made = message
        if !keepsClientID { made.clientID = "srv-\(name).\(seq)" }
        chat.messages.append(made)
        chats[name] = chat
        chats[name]?.messages[seq - 1].event = head + 1
        let event = publish("message.added", channel: chat.channel, thread: name, object: messageObject(name, seq), tells: tells)
        chats[name]?.activity = event
    }

    func renameChannel(_ channel: String) {
        guard present[channel] == true else { return }
        channelNames[channel] = "\(channel)-\(head)"
        _ = publish("channel.changed", channel: channel, object: channelObject(channel, personal: false))
    }

    func churn(_ channel: String) {
        if present[channel] == true {
            let object = channelObject(channel, personal: true)
            present[channel] = false
            _ = publish("channel.removed", channel: channel, object: object)
        } else {
            present[channel] = true
            readAll(in: channel, onlyVisible: false)
            _ = publish("channel.added", channel: channel, object: channelObject(channel, personal: true))
        }
    }

    func memberChanged(_ channel: String) {
        guard present[channel] == true else { return }
        left[channel]?.toggle()
        let member: [String: Any] = ["channel_id": channel, "id": bob, "kind": "person", "left": left[channel] ?? false, "name": "Bob"]
        _ = publish(left[channel] == false ? "member.added" : "member.changed", channel: channel, object: member)
    }

    private func readAll(in channel: String, onlyVisible: Bool) {
        for name in Array(chats.keys) where chats[name]?.channel == channel && (!onlyVisible || visible(name)) {
            let count = chats[name]?.messages.count ?? 0
            chats[name]?.read = count
        }
    }

    func resetEntry(_ scope: Any) -> Entry {
        Entry(id: -1, bytes: Wire.reset(scope, cursor: head))
    }

    func trim() {
        log.removeAll()
        floor = head
    }


    func respond(_ request: HTTPRequest) -> HTTPResponse {
        let parts = request.path.split(separator: "?", maxSplits: 1).map(String.init)
        let route = parts[0].split(separator: "/").map(String.init)
        let query = Dictionary(uniqueKeysWithValues: (parts.count > 1 ? parts[1] : "").split(separator: "&").compactMap { pair -> (String, String)? in
            let kv = pair.split(separator: "=").map(String.init)
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        })
        let missing = ((try? Wire.exchange("refusal-not-found")) ?? HTTPResponse(status: 404, body: Data()))
        let answer = { (body: [String: Any], status: Int) -> HTTPResponse in (try? Wire.answer(body, seq: self.head, status: status)) ?? missing }
        guard route.count >= 3 || route == ["v1", "me"] else { return missing }
        let get = request.method == .get
        if route == ["v1", "me"] { return answer(me(), 200) }
        let last = route.last ?? ""
        if route[1] == "channels" {
            if route.count == 4, get, last == "threads" { return channelThreads(route[2], query, answer) ?? missing }
            if route.count == 4, get, last == "members" { return present[route[2]] == true ? answer(members(route[2]), 200) : missing }
            if route.count == 3, !get { return markChannel(route[2], request.body, answer) ?? missing }
            if route.count == 4, !get, last == "threads" { return startThread(route[2], request.body, answer) ?? missing }
        }
        if route[1] == "threads" {
            if route.count == 3, get { return visible(route[2]) ? answer(threadObject(route[2], personal: true, reading: true), 200) : missing }
            if route.count == 3, !get { return markThread(route[2], request.body, answer) ?? missing }
            if route.count == 4, get, last == "messages" { return messages(route[2], query, answer) ?? missing }
            if route.count == 4, !get, last == "messages" { return post(route[2], request.body, answer) ?? missing }
        }
        return missing
    }

    private func me() -> [String: Any] {
        ["person": ["id": ada, "name": "Ada"], "server": ["id": id], "inbox_open": 0,
         "channels": Self.channels.filter { present[$0] == true }.map { channelObject($0, personal: true) }]
    }

    private func members(_ channel: String) -> [String: Any] {
        ["members": [ada, bob].map { ["channel_id": channel, "id": $0, "kind": "person", "left": $0 == bob && left[channel] == true, "name": $0] as [String: Any] }]
    }

    private func channelThreads(_ channel: String, _ query: [String: String], _ answer: ([String: Any], Int) -> HTTPResponse) -> HTTPResponse? {
        guard present[channel] == true else { return nil }
        let below = query["before"].flatMap(Int.init) ?? .max
        let all = chats.keys.filter { chats[$0]?.channel == channel && visible($0) && (chats[$0]?.activity ?? 0) < below }
            .sorted { (chats[$0]?.activity ?? 0) > (chats[$1]?.activity ?? 0) }
        var body: [String: Any] = ["threads": all.prefix(Self.page).map { threadObject($0, personal: true) }]
        if all.count > Self.page, let last = all.prefix(Self.page).last { body["next"] = String(chats[last]?.activity ?? 0) }
        return answer(body, 200)
    }

    private func messages(_ name: String, _ query: [String: String], _ answer: ([String: Any], Int) -> HTTPResponse) -> HTTPResponse? {
        guard visible(name), let chat = chats[name] else { return nil }
        let below = query["before_seq"].flatMap(Int.init) ?? chat.messages.count + 1
        let seqs = (1 ... max(0, below - 1)).filter { $0 <= chat.messages.count }.reversed().prefix(5)
        return answer(["messages": seqs.map { messageObject(name, $0) }, "last_read_seq": chat.read], 200)
    }

    private func post(_ name: String, _ body: Data?, _ answer: ([String: Any], Int) -> HTTPResponse) -> HTTPResponse? {
        guard visible(name), var chat = chats[name], let body, let sent = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let clientID = sent["client_id"] as? String, let text = sent["text"] as? String
        else { return nil }
        received += 1
        if let held = stored[clientID] { return answer(posted(held.thread, held.seq), 200) }
        let seq = chat.messages.count + 1
        let before = chat.read
        chat.messages.append(Message(author: ada, clientID: clientID, text: text))
        chat.read = seq
        chats[name] = chat
        chats[name]?.messages[seq - 1].event = head + 1
        let event = publish("message.added", channel: chat.channel, thread: name, object: messageObject(name, seq))
        chats[name]?.activity = event
        stored[clientID] = (name, seq, event)
        if before < seq - 1 { _ = publish("thread.read", channel: chat.channel, thread: name, object: threadObject(name, personal: true, saying: true)) }
        let reply = answer(posted(name, seq), 201)
        if chat.agent, chat.open == nil, seq % 2 == 0 { startTurn(name) }
        return reply
    }

    private func posted(_ name: String, _ seq: Int) -> [String: Any] {
        var object = messageObject(name, seq)
        object["channel"] = ["id": chats[name]?.channel ?? "", "unread": channelUnread(chats[name]?.channel ?? "")]
        return object
    }

    /// A thread the person starts: a name not used yet, its first message theirs, then `thread.added` and the message's `message.added`.
    private func startThread(_ channel: String, _ body: Data?, _ answer: ([String: Any], Int) -> HTTPResponse) -> HTTPResponse? {
        guard present[channel] == true, let body, let sent = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let clientID = sent["client_id"] as? String, let text = sent["text"] as? String
        else { return nil }
        if let held = stored[clientID] { return answer(threadObject(held.thread, personal: true, saying: true), 200) }
        guard let name = Self.names.first(where: { chats[$0] == nil }) else { return nil }
        chats[name] = Chat(channel: channel, restricted: false, title: "T", messages: [Message(author: ada, clientID: clientID, text: text)], read: 1)
        stored[clientID] = (name, 1, 0)
        let added = publish("thread.added", channel: channel, thread: name, object: threadObject(name, personal: false))
        chats[name]?.messages[0].event = head + 1
        let event = publish("message.added", channel: channel, thread: name, object: messageObject(name, 1))
        chats[name]?.activity = event
        stored[clientID] = (name, 1, event)
        _ = added
        return answer(threadObject(name, personal: true, saying: true), 201)
    }

    private func markThread(_ segment: String, _ body: Data?, _ answer: ([String: Any], Int) -> HTTPResponse) -> HTTPResponse? {
        let name = String(segment.dropLast(":read".count))
        guard segment.hasSuffix(":read"), visible(name), let body, let sent = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let seq = sent["seq"] as? Int, let chat = chats[name]
        else { return nil }
        chats[name]?.read = max(chat.read, min(seq, chat.messages.count))
        _ = publish("thread.read", channel: chat.channel, thread: name, object: threadObject(name, personal: true, saying: true))
        return answer(threadObject(name, personal: true, saying: true), 200)
    }

    /// A channel read up to a cursor reads what was said at or before it and nothing after; a cursor ahead of the server's is
    /// refused (422), one behind what is read changes nothing, and the answer's `unread` is true when something newer is unread.
    private func markChannel(_ segment: String, _ body: Data?, _ answer: ([String: Any], Int) -> HTTPResponse) -> HTTPResponse? {
        let channel = String(segment.dropLast(":read".count))
        guard segment.hasSuffix(":read"), present[channel] == true, let body, let sent = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let upTo = sent["up_to"] as? Int
        else { return nil }
        guard upTo <= head else { return refused(422) }
        let wasUnread = channelUnread(channel)
        for name in chats.keys.sorted() where chats[name]?.channel == channel && visible(name) {
            guard var chat = chats[name] else { continue }
            chat.read = max(chat.read, (chat.messages.lastIndex { $0.event <= upTo }).map { $0 + 1 } ?? 0)
            chats[name] = chat
        }
        marks[channel] = max(marks[channel] ?? 0, upTo)
        if wasUnread { _ = publish("channel.changed", channel: channel, object: channelObject(channel, personal: true, marking: true)) }
        return answer(channelObject(channel, personal: true, marking: true), 200)
    }

    private func refused(_ status: Int) -> HTTPResponse {
        (try? Wire.answer(["error": ["code": "validation", "message": "up_to is ahead of the server.", "field_errors": [Any]()]], seq: head, status: status))
            ?? HTTPResponse(status: status, body: Data())
    }
}
#endif
