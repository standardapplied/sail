import Foundation

/// Everything a call to the server can end in other than its answer.
public enum SailError: Error, Equatable, Sendable {
    /// The server said no, in its own words.
    case refused(Refusal)
    /// The server answered with a shape this client cannot read.
    case undecodable(Undecodable)
    /// The server answered with a status and no refusal to explain it.
    case unexpected(route: String, status: Int)
    /// The server could not be reached, or the connection to it broke.
    case unreachable(String)
    /// What answered a request for an event stream is not one: the content type it named, if any.
    /// Something between this client and the server answered in its place.
    case notAnEventStream(route: String, contentType: String?)
    /// The request cannot be sent as it was written: why.
    case unsendable(String)
    /// The server's answer is of a newer wire than this app knows, `version` where it knows up to
    /// ``SailJSON/schemaVersion``. The app is not guessing at the body: it shows its update notice.
    case newerThanThisApp(route: String, version: Int)
    /// The call needs a sign-in this client does not hold now: none or another person's, and then
    /// nothing was asked, or the one it was asked with, which the server says has ended. Said in
    /// Sail's words, never the server's.
    case signIn(SignIn)
}

/// The sign-in a call needed and this client does not hold.
public enum SignIn: Equatable, Sendable {
    /// No one is signed in.
    case signedOut
    /// Someone other than `owner`, whose call it is, is signed in.
    case another(owner: String, signedIn: String)
    /// The server says the session the call was asked with has ended.
    case ended

    /// What a person reads: what is so, then what they can do. An ended sign-in is said in the
    /// welcome's words: what the runner holds is still there once they sign in again.
    public var lines: [String] {
        switch self {
        case .signedOut: ["You are signed out of the server.", "Sign in to reach the runner."]
        case let .another(owner, signedIn): ["This terminal is \(owner)'s, and \(signedIn) is signed in.", "Sign in as \(owner) to reach it."]
        case .ended: ["Your sign-in ended.", "Your sessions on the runner kept running.", "Sign in again with your passkey."]
        }
    }
}

/// A refusal as the server words it, kept verbatim: what it is, what happened, and what to do.
/// `action` is the fix as a person reads it; `remedy` is the same fix as words and commands, sent
/// when it names a command, so a client can render each command for its own reader. `fieldErrors`
/// name what the refusal is about, field by field, when the server says.
public struct Refusal: Codable, Equatable, Sendable {
    public let code: Open<ErrorCode>
    public let message: String
    public let action: String?
    public let remedy: [RemedyPart]
    public let fieldErrors: [FieldError]
    /// The seconds the answer's `Retry-After` header asked to be waited for, when it sent one: not part of the body, so nil from
    /// a decoded body alone and never encoded.
    public let retryAfter: Int?
    /// Who moved the row a write was refused over, from beside the refusal in a `409` that says so (WIRE.md 4zze): nil from the
    /// refusal's own body and never encoded in it.
    public let moved: RowMoved?

    public init(
        code: Open<ErrorCode>, message: String, action: String? = nil, remedy: [RemedyPart] = [],
        fieldErrors: [FieldError] = [], retryAfter: Int? = nil, moved: RowMoved? = nil
    ) {
        self.code = code
        self.message = message
        self.action = action
        self.remedy = remedy
        self.fieldErrors = fieldErrors
        self.retryAfter = retryAfter
        self.moved = moved
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        code = try fields.decode(Open<ErrorCode>.self, forKey: .code)
        message = try fields.decode(String.self, forKey: .message)
        action = try fields.decodeIfPresent(String.self, forKey: .action)
        remedy = try fields.decodeIfPresent([RemedyPart].self, forKey: .remedy) ?? []
        fieldErrors = try fields.decodeIfPresent([FieldError].self, forKey: .fieldErrors) ?? []
        retryAfter = nil
        moved = nil
    }

    /// This refusal as the answer that carried it sent it, with its `Retry-After` and what it says beside the refusal.
    func answered(toWait seconds: Int?, moved: RowMoved?) -> Self {
        Self(code: code, message: message, action: action, remedy: remedy, fieldErrors: fieldErrors, retryAfter: seconds, moved: moved)
    }

    private enum CodingKeys: String, CodingKey {
        case code, message, action, remedy
        case fieldErrors = "field_errors"
    }
}

/// Who last wrote a row a write was refused over, and when (WIRE.md 4zze, shared optimistic concurrency): by name where the
/// server gives one.
public struct RowMoved: Codable, Equatable, Sendable {
    public let updatedBy: String
    public let updatedByName: String?
    public let updatedAt: Date

    public init(updatedBy: String, updatedByName: String? = nil, updatedAt: Date) {
        self.updatedBy = updatedBy
        self.updatedByName = updatedByName
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case updatedBy = "updated_by"
        case updatedByName = "updated_by_name"
        case updatedAt = "updated_at"
    }
}

extension SailError {
    /// Who moved the row this write was refused over; nil for anything else.
    public var moved: RowMoved? {
        guard case let .refused(refusal) = self else { return nil }
        return refusal.moved
    }
}

/// One thing a refusal is about: a field of the request, or a fact the server names (the node a
/// run executed on, say), what the server says of it, and what to do where it knows (WIRE.md 4zzf,
/// omitted where it does not; a blank one is none).
public struct FieldError: Codable, Equatable, Sendable {
    public let field: String
    public let message: String
    public let remedy: String?

    public init(field: String, message: String, remedy: String? = nil) {
        self.field = field
        self.message = message
        self.remedy = remedy.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            field: try fields.decode(String.self, forKey: .field), message: try fields.decode(String.self, forKey: .message),
            remedy: try fields.decodeIfPresent(String.self, forKey: .remedy)
        )
    }
}

/// What a form says where something is wrong or was refused, under a field or for the whole of it: the sentence, and what to do
/// where there is something to do. The one value every form keeps and every surface draws, sentence first.
public struct FieldProblem: Equatable, Sendable {
    public let said: String
    public let remedy: String?

    public init(_ said: String, remedy: String? = nil) {
        self.said = said
        self.remedy = remedy
    }

    /// What the server says of one field.
    public init(_ error: FieldError) {
        self.init(error.message, remedy: error.remedy)
    }

    /// `said` of `error`, with the remedy of the first of its field errors that `about` takes and that has one: the fields a form
    /// says `said` under, or, for words over the whole form, any.
    public init(_ said: String, of error: SailError, about: (String) -> Bool = { _ in true }) {
        let fields: [FieldError] = if case let .refused(refusal) = error { refusal.fieldErrors } else { [] }
        self.init(said, remedy: fields.first { $0.remedy != nil && about($0.field) }?.remedy)
    }

    /// Several said as one: their sentences in order, and each remedy once; nil of none.
    public static func joined(_ problems: [Self]) -> Self? {
        guard !problems.isEmpty else { return nil }
        var seen: Set<String> = []
        let remedies = problems.compactMap(\.remedy).filter { seen.insert($0).inserted }
        return Self(problems.map(\.said).joined(separator: " "), remedy: remedies.isEmpty ? nil : remedies.joined(separator: " "))
    }

    /// Sentence, then remedy: a line each, as it is drawn and read aloud.
    public var lines: [String] {
        [said] + (remedy.map { [$0] } ?? [])
    }
}

/// One part of a remedy: words, or a command to run.
public enum RemedyPart: Codable, Equatable, Sendable {
    case words(String)
    case command(run: Open<Runner>, verb: String, args: [String])

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try fields.decodeIfPresent(String.self, forKey: .text) {
            self = .words(text)
        } else {
            self = .command(
                run: try fields.decode(Open<Runner>.self, forKey: .run),
                verb: try fields.decode(String.self, forKey: .verb),
                args: try fields.decode([String].self, forKey: .args)
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .words(text):
            try fields.encode(text, forKey: .text)
        case let .command(run, verb, args):
            try fields.encode(run, forKey: .run)
            try fields.encode(verb, forKey: .verb)
            try fields.encode(args, forKey: .args)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case text, run, verb, args
    }
}

/// Who runs a remedy's command: `sail` on the box that answered, `sail` on a thin client, or
/// another program.
public enum Runner: String, CaseIterable, Sendable {
    case sail, client, program
}

/// An answer this client could not read: the route that gave it, the field as the server spells
/// it (`rooms[0].created_at`), and why.
public struct Undecodable: Equatable, Sendable, CustomStringConvertible {
    public let route: String
    public let field: String
    public let reason: String

    public init(route: String, field: String, reason: String) {
        self.route = route
        self.field = field
        self.reason = reason
    }

    public var description: String {
        "\(route) answered \(field) that this client cannot read: \(reason)"
    }
}

extension SailError: CustomStringConvertible {
    /// What went wrong, in words a person reads, by its kind: the server's sentence for a refusal;
    /// never a route, which goes to a log only (``route``).
    public var description: String {
        switch self {
        case let .refused(refusal): refusal.message
        case .undecodable: "The server sent an answer this app cannot read."
        case .newerThanThisApp: "Sail needs to be updated to read what your server sends."
        case let .unexpected(_, status): "The server answered with an error (\(status))."
        case .notAnEventStream: "The server's proxy answered in place of its event stream."
        case let .unsendable(reason): reason
        case let .unreachable(reason): "Sail could not reach the server: \(reason)"
        case let .signIn(needed): needed.lines[0]
        }
    }

    /// Whether asking again may mend it, so Try Again is offered wherever it is said: every failure
    /// but an ended sign-in, which only signing in again mends (the welcome comes by itself), and an
    /// answer of a newer wire, which only an update mends.
    public var mayTryAgain: Bool {
        self != .signIn(.ended) && !needsUpdate
    }

    /// Whether the command it ended certainly changed nothing on the server: the server refused it in words, not as an error of its
    /// own, or it was never sent. Any other failure (unreached, cut, the server's own error, an answer this app cannot read) may come
    /// after the server did it.
    public var tookNothing: Bool {
        switch self {
        case let .refused(refusal): refusal.code != .known(.internal)
        case .unsendable, .signIn: true
        case .undecodable, .unexpected, .unreachable, .notAnEventStream, .newerThanThisApp: false
        }
    }

    /// Whether, as the answer to a command sent again as it was under its client id, it says the server holds nothing made under
    /// that id: a conflict, which the server finds only after it looked the client id up and found nothing (a channel's name
    /// taken, `ChannelStore.createChannel`; `ThreadStore.createThread` has none before its lookup). Any other refusal (the
    /// request's rate, the person's access or standing, which `createChannel` checks before its lookup and answers as a body
    /// it does not take, the sign-in) says nothing of an earlier attempt.
    public var settlesARetry: Bool {
        if case let .refused(refusal) = self { refusal.code == .known(.conflict) } else { false }
    }

    /// Whether what it ended is worth asking again soon by itself: the server was not reached or failed, or it turned the
    /// request away for its rate alone. A refusal in other words is the server's answer until something changes.
    public var passes: Bool {
        if case let .refused(refusal) = self { refusal.code == .known(.rateLimited) || refusal.code == .known(.internal) } else { !tookNothing }
    }

    /// Whether only a newer Sail can read what the control plane sent.
    public var needsUpdate: Bool {
        if case .newerThanThisApp = self { true } else { false }
    }

    /// What went wrong as a person reads it where the control plane's address is known: the address
    /// said in place of the transport's own text ("Sail cannot reach the control plane at
    /// main.acme.dev."); a refusal is the server's sentence, as ``description`` says it.
    public func said(at address: String) -> String {
        guard !address.isEmpty else { return description }
        return switch self {
        case .unreachable: "Sail cannot reach the server at \(address)."
        case let .unexpected(_, status): "The server at \(address) answered with an error (\(status))."
        case .undecodable: "The server at \(address) sent an answer this app cannot read."
        case .newerThanThisApp: description
        case .notAnEventStream: "The server's proxy at \(address) answered in place of its event stream."
        case .refused, .unsendable, .signIn: description
        }
    }

    /// The route the failure came from, for a log; nil for one that names none.
    public var route: String? {
        switch self {
        case let .undecodable(undecodable): undecodable.route
        case let .unexpected(route, _), let .notAnEventStream(route, _), let .newerThanThisApp(route, _): route
        case .refused, .unsendable, .unreachable, .signIn: nil
        }
    }
}
