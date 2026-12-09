import Foundation

/// One route of the API and the answer it gives: what to send, and how to read what comes back.
public struct Endpoint<Response: Decodable & Sendable>: Sendable {
    public let request: HTTPRequest

    package init(
        _ method: HTTPMethod, _ segments: [String], action: String? = nil, query: [(String, String?)] = [], headers: [String: String] = [:],
        body: Data? = nil
    ) {
        var request = HTTPRequest(method, segments, action: action, query: query, body: body)
        request.headers.merge(headers) { _, given in given }
        self.request = request
    }

    /// The answer `response` gives: its body on success, the server's refusal otherwise. A route
    /// that answers nothing is done on any success, its body never read.
    public func decode(_ response: HTTPResponse) throws(SailError) -> Response {
        if let done = NoContent() as? Response, (200 ..< 300).contains(response.status) { return done }
        return try SailJSON.decode(response, route: request.route)
    }
}

/// What a route that sends no bytes back answers (a 204): that it was done.
public struct NoContent: Decodable, Equatable, Sendable {
    public init() {}
}

/// The API's paths, each spelled once, as the segments a request escapes.
package enum Route {
    package static let whoami = ["v1", "whoami"]
    package static let health = ["v1", "health"]
    package static let projects = ["v1", "projects"]
    package static let rooms = ["v1", "rooms"]
    package static let specs = ["v1", "specs"]
    package static let eventStream = ["v1", "events", "stream"]
    package static let changes = ["v1", "changes"]
    package static let terminalTickets = ["v1", "terminal", "tickets"]
    package static let attention = ["v1", "attention"]
    package static let logins = ["v1", "logins"]
    package static let passkeys = ["v1", "passkeys"]
    package static let agents = ["v1", "agents"]
    package static let registerStart = ["v1", "auth", "register", "start"]
    package static let registerFinish = ["v1", "auth", "register", "finish"]
    package static let loginStart = ["v1", "auth", "login", "start"]
    package static let loginFinish = ["v1", "auth", "login", "finish"]
    package static let ticketHeader = "X-Enrollment-Ticket"

    package static func room(_ id: String) -> [String] {
        rooms + [id]
    }

    package static func messages(room id: String) -> [String] {
        room(id) + ["messages"]
    }

    package static func spec(_ id: String) -> [String] {
        specs + [id]
    }

    package static func workspaces(project: String) -> [String] {
        projects + [project, "workspaces"]
    }

    package static func workspace(_ name: String, project: String) -> [String] {
        workspaces(project: project) + [name]
    }
}

/// The server's JSON, read and written one way: each key as its model spells it, and an instant as
/// ISO-8601 with milliseconds, so a model encoded here decodes here to itself.
package enum SailJSON {
    package static func decode<Response: Decodable>(_ response: HTTPResponse, route: String) throws(SailError) -> Response {
        guard (200 ..< 300).contains(response.status) else {
            throw refusal(response, route: route)
        }
        return try decode(Response.self, from: response.body, route: route)
    }

    /// The version of the wire's shapes this client reads. A body of a greater one is refused
    /// before any of it is read.
    package static let schemaVersion = 1

    package static func decode<Value: Decodable>(_ type: Value.Type, from data: Data, route: String) throws(SailError) -> Value {
        do {
            return try decoder().decode(Checked<Value>.self, from: data).value
        } catch let newer as NewerWire {
            throw .newerThanThisApp(route: route, version: newer.version)
        } catch {
            throw .undecodable(undecodable(error, route: route))
        }
    }

    package static func encode(_ value: some Encodable) throws(SailError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var text = encoder.singleValueContainer()
            try text.encode(instant(date))
        }
        do {
            return try encoder.encode(value)
        } catch {
            throw .unsendable("\(Swift.type(of: value)) does not encode as JSON: \(error)")
        }
    }

    /// The refusal a failed answer carries, or the bare status when it carries none.
    package static func refusal(_ response: HTTPResponse, route: String) -> SailError {
        guard let envelope = try? decoder().decode(Envelope.self, from: response.body) else {
            return .unexpected(route: route, status: response.status)
        }
        return .refused(envelope.error.asked(toWait: RetryAfter.seconds(response.headers["retry-after"])))
    }

    private struct NewerWire: Error {
        let version: Int
    }

    /// A body read once: its `schema_version` is looked at before any of the rest, so a newer wire
    /// is refused whatever shape it has and no second parse is made.
    private struct Checked<Value: Decodable>: Decodable {
        let value: Value

        init(from decoder: any Decoder) throws {
            let version = try? decoder.container(keyedBy: Key.self).decodeIfPresent(Int.self, forKey: .schemaVersion)
            if let version, version > SailJSON.schemaVersion { throw NewerWire(version: version) }
            value = try Value(from: decoder)
        }

        private enum Key: String, CodingKey {
            case schemaVersion = "schema_version"
        }
    }

    private struct Envelope: Decodable {
        let error: Refusal
    }

    /// `date` as the server writes an instant: ISO-8601 in UTC to the nearest millisecond. The
    /// fraction is written here, from the rounded instant, since a formatter that cuts a fraction
    /// short would write the millisecond before one a `Double` holds a hair under.
    private static func instant(_ date: Date) -> String {
        let milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let fraction = (milliseconds % 1000 + 1000) % 1000
        let second = Date(timeIntervalSince1970: TimeInterval(milliseconds - fraction) / 1000)
        return Date.ISO8601FormatStyle().format(second).dropLast() + "." + String(fraction + 1000).dropFirst() + "Z"
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            do {
                return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
            } catch {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "'\(text)' is not an ISO-8601 instant")
                )
            }
        }
        return decoder
    }

    private static func undecodable(_ error: any Error, route: String) -> Undecodable {
        guard let said = (error as? DecodingError)?.said else {
            return Undecodable(route: route, field: "(body)", reason: "\(error)")
        }
        return Undecodable(route: route, field: field(said.path), reason: said.reason)
    }

    /// `path` as the server spells it: `rooms[0].created_at`.
    package static func field(_ path: [any CodingKey]) -> String {
        guard !path.isEmpty else { return "(body)" }
        return path.reduce(into: "") { field, key in
            if let index = key.intValue {
                field += "[\(index)]"
            } else {
                field += (field.isEmpty ? "" : ".") + key.stringValue
            }
        }
    }
}

extension DecodingError {
    /// Where the error is in the body and why, in the words an ``Undecodable`` says.
    package var said: (path: [any CodingKey], reason: String)? {
        switch self {
        case let .keyNotFound(key, context): (context.codingPath + [key], "it is missing")
        case let .valueNotFound(_, context): (context.codingPath, "it is null")
        case let .typeMismatch(type, context): (context.codingPath, "it is not \(type)")
        case let .dataCorrupted(context): (context.codingPath, context.debugDescription)
        @unknown default: nil
        }
    }
}
