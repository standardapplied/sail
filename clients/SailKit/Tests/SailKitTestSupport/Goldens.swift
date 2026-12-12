import Foundation

/// The goldens the server's `ClientGoldensTest` writes, read where it writes them, so every shape
/// a test decodes is one the server produced; and in `transcripts`, chats a real server stored as
/// pages of its items, every id, field and order as logged and only their words made neutral.
public enum Goldens {
    static let root = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Goldens")

    /// The instant the server's golden writer pins its clock to, in milliseconds since 1970: one
    /// with a fraction, so an instant read to the second is not the instant written.
    public static let pinnedMilliseconds: Int64 = 1_794_387_600_656

    public static func bytes(_ path: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: root.appending(path: path)))
    }

    /// The names of the files in `directory`, without their extension, in name order.
    public static func names(in directory: String) throws -> [String] {
        try FileManager.default
            .contentsOfDirectory(atPath: root.appending(path: directory).path)
            .map { ($0 as NSString).deletingPathExtension }
            .sorted()
    }

    /// The files of `wire/` that are frames of the stream, not a request and its answer, start with this.
    public static let streamFramePrefix = "stream-"

    /// The recorded examples the kit does not know yet, which the server records in `wire-next/`:
    /// none when the folder is not there. A file the kit reads moves to `wire/` in the pull request
    /// that teaches it.
    public static var namesWaiting: [String] {
        get throws {
            guard FileManager.default.fileExists(atPath: root.appending(path: "wire-next").path) else { return [] }
            return try names(in: "wire-next")
        }
    }

    /// The object `path` holds.
    public static func object(_ path: String) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: Data(bytes(path))) as? [String: Any] else {
            throw GoldenError(reason: "\(path) does not hold an object")
        }
        return object
    }

    /// Pty frames the host's `PtyWire` wrote, by their message name, as their full wire bytes: one of
    /// every frame (`frames/frames.json`), or what the host sent one attach (`replay/…`).
    public static func frames(_ path: String = "frames/frames.json") throws -> [(name: String, wire: [UInt8])] {
        let frames = try object(path)["frames"] as? [[String: String]] ?? []
        return try frames.map { frame in
            guard let name = frame["name"], let hex = frame["hex"] else {
                throw GoldenError(reason: "a frame without a name or hex")
            }
            return (name, try bytes(hex: hex))
        }
    }

    /// Each stream the host's `TermModes` was fed, the bytes it restores the modes the stream left
    /// with before a replay that starts after them, and the bytes that take those modes off a
    /// terminal that was shown the stream.
    public static func restores() throws -> [(stream: String, restore: String, leave: String)] {
        guard let pairs = try JSONSerialization.jsonObject(with: Data(bytes("modes/restores.json"))) as? [[String: String]] else {
            throw GoldenError(reason: "restores.json does not hold a list of streams")
        }
        return try pairs.map { pair in
            guard let stream = pair["stream"], let restore = pair["restore"], let leave = pair["leave"] else {
                throw GoldenError(reason: "a stream without its restore or its leave")
            }
            return (stream, restore, leave)
        }
    }

    /// What a ticket of each action admits, by its action's wire name: the host's `PtyMessage`
    /// names its own `PtyTickets` lets through, as the host's `TicketAdmitsGoldenTest` asked them.
    public static func admits() throws -> [String: Set<String>] {
        try object("tickets/admits.json").mapValues { Set($0 as? [String] ?? []) }
    }

    /// The handshake magic the host's `PtyWire` sends.
    public static func magic() throws -> [UInt8] {
        try bytes(hex: object("frames/frames.json")["magic"] as? String ?? "")
    }

    /// The largest payload the host's `PtyWire` sends.
    public static func maxPayload() throws -> Int {
        guard let largest = try object("frames/frames.json")["max_payload"] as? Int else {
            throw GoldenError(reason: "frames.json names no max_payload")
        }
        return largest
    }

    /// How the server answers a request for its event stream: `open` when it streams, `full` when
    /// every stream it allows is taken. The status, and the headers a reader acts on.
    public static func streamAnswer(_ name: String) throws -> (status: Int, headers: [String: String]) {
        guard var answer = try object("events/answers.json")[name] as? [String: Any],
              let status = answer.removeValue(forKey: "status") as? Int
        else {
            throw GoldenError(reason: "answers.json holds no \(name) answer")
        }
        return (status, answer.compactMapValues { $0 as? String })
    }

    /// The id of each change the recorded resumed stream sends, in order: the position a reconnect
    /// after it resumes from, a re-told row's the position of what re-told it.
    public static func changeIds() throws -> [String] {
        String(decoding: try bytes("events/resumed-stream.sse"), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.hasPrefix("id: ") }
            .map { String($0.dropFirst(4)) }
    }

    /// The seq of each change the recorded page of the change feed holds, in order.
    public static func changeSeqs() throws -> [String] {
        let body = try object("http/changes.json")["response"] as? [String: Any]
        let changes = (body?["body"] as? [String: Any])?["changes"] as? [[String: Any]] ?? []
        return changes.compactMap { ($0["seq"] as? Int).map(String.init) }
    }

    /// The words of `vocabulary` the server's own enum holds.
    public static func vocabulary(_ vocabulary: String) throws -> [String] {
        let words = try object("vocabulary/vocabulary.json")[vocabulary] as? [Any] ?? []
        return words.map { word in
            (word as? [String: Any]).flatMap { $0["code"] as? String } ?? String(describing: word)
        }
    }

    static func bytes(hex: String) throws -> [UInt8] {
        let digits = Array(hex.utf8)
        guard digits.count.isMultiple(of: 2) else { throw GoldenError(reason: "odd hex: \(hex)") }
        return try stride(from: 0, to: digits.count, by: 2).map { index in
            guard let byte = UInt8(String(decoding: digits[index ..< index + 2], as: UTF8.self), radix: 16) else {
                throw GoldenError(reason: "not hex: \(hex)")
            }
            return byte
        }
    }
}

/// One request the server's test sent and the answer its router gave, as `http/<name>.json` holds:
/// an answer that sent no bytes (a 204) records no body, and is read as an empty one. The wire's
/// are in `wire`.
public struct Exchange: Sendable {
    public let method: String
    public let path: String
    public let requestBody: Data?
    public let status: Int
    /// The headers of the answer a client acts on, where the server sent one: its position.
    public let headers: [String: String]
    public let body: Data

    public init(_ name: String, in folder: String = "http") throws {
        let golden = try Goldens.object("\(folder)/\(name).json")
        guard let request = golden["request"] as? [String: Any],
              let response = golden["response"] as? [String: Any],
              let method = request["method"] as? String,
              let path = request["path"] as? String,
              let status = response["status"] as? Int
        else {
            throw GoldenError(reason: "\(folder)/\(name).json is not a request and its response")
        }
        self.method = method
        self.path = path
        self.status = status
        self.headers = response["headers"] as? [String: String] ?? [:]
        self.requestBody = try request["body"].map { try JSONSerialization.data(withJSONObject: $0) }
        self.body = try response["body"].map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
    }

    /// A recorded answer given to another request: a refusal one route recorded, as another route
    /// may answer with it.
    public init(method: String, path: String, status: Int, body: Data) {
        self.method = method
        self.path = path
        self.status = status
        self.body = body
        requestBody = nil
        headers = [:]
    }

    private init(_ exchange: Exchange, body: Data) {
        method = exchange.method
        path = exchange.path
        requestBody = exchange.requestBody
        status = exchange.status
        headers = exchange.headers
        self.body = body
    }

    /// This exchange with the response body's value at `path` replaced by `value`, or removed when
    /// `value` is nil: a server's answer altered as a test needs, never a shape typed by hand.
    public func altered(at path: [any JSONPathStep], to value: Any?) throws -> Exchange {
        let object = try JSONSerialization.jsonObject(with: body)
        return Exchange(self, body: try JSONSerialization.data(withJSONObject: replacing(object, at: path[...], with: value)))
    }

    /// This agents answer with `offers` listed after its own, as a server that knew more harnesses
    /// would list them.
    public func offering(_ offers: [[String: Any]]) throws -> Exchange {
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        guard let offered = object?["offered"] as? [Any] else { throw GoldenError(reason: "\(path) offers nothing") }
        return try altered(at: ["offered"], to: offered + offers)
    }

    /// This agents answer with `harness` opening only as a terminal, as a server answers of a
    /// harness with no chat form.
    public func terminalOnly(_ harness: String) throws -> Exchange {
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        guard let offered = object?["offered"] as? [[String: Any]] else { throw GoldenError(reason: "\(path) offers nothing") }
        return try altered(at: ["offered"], to: offered.map { offer in
            guard offer["harness"] as? String == harness else { return offer }
            return offer.merging(["forms": ["terminal"]]) { $1 }.filter { $0.key != "chat" }
        })
    }

    /// A harness no client has heard of, declared as the server declares one in its own words: its
    /// own sign-in, a key stored for it, its own mode and, `risky`, a second that warns, opening
    /// only as a terminal; refused and said `unavailable` where that is given.
    public static func madeUpOffer(_ display: String, risky: Bool = false, unavailable: String? = nil) -> [String: Any] {
        let own: [String: Any] = ["mode": "own", "label": "\(display)'s own", "about": "Uses \(display)'s default mode.", "risky": false]
        let reckless: [String: Any] = ["mode": "reckless", "label": "Reckless", "about": "Runs anything without asking.", "risky": true]
        var offer: [String: Any] = [
            "harness": display.lowercased().replacingOccurrences(of: " ", with: "-"), "display": display, "mode_default": "own", "inside": true,
            "modes": risky ? [own, reckless] : [own], "forms": ["terminal"],
            "kinds": [["kind": "token", "label": "\(display) token", "how": [["text": "Create a token in \(display)'s settings"]]]],
            "login": ["name": "default", "kind": "token"],
            "sign_in": ["name": "Your \(display) account", "signed_in": false, "how": [["text": "Sign in with \(display) when it starts."]]],
        ]
        if let unavailable {
            offer["refusal"] = ["code": "harness_not_installed", "message": "\(display) is not installed in harbor's workspaces.", "action": "An admin adds it to harbor's agent install list.", "field_errors": [Any]()]
            offer["unavailable"] = unavailable
        }
        return offer
    }

    private func replacing(_ node: Any, at path: ArraySlice<any JSONPathStep>, with value: Any?) throws -> Any {
        guard let step = path.first else { return value as Any }
        switch (step, node) {
        case let (key as String, object as [String: Any]):
            var object = object
            let rest = path.dropFirst()
            if rest.isEmpty, value == nil {
                object[key] = nil
            } else {
                object[key] = try replacing(object[key] as Any, at: rest, with: value)
            }
            return object
        case let (index as Int, array as [Any]) where array.indices.contains(index):
            var array = array
            array[index] = try replacing(array[index], at: path.dropFirst(), with: value)
            return array
        default:
            throw GoldenError(reason: "no \(step) in \(node)")
        }
    }
}

extension Date {
    /// This instant to the millisecond, as the server writes one.
    public var milliseconds: Int64 {
        Int64((timeIntervalSince1970 * 1000).rounded())
    }
}

/// A key or an index into a golden's JSON.
public protocol JSONPathStep: Sendable {}
extension String: JSONPathStep {}
extension Int: JSONPathStep {}

public struct GoldenError: Error, CustomStringConvertible {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }

    public var description: String {
        reason
    }
}
