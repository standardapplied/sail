import Foundation

/// The agent a chat opens with: its harness, the chat mode it starts in, the model the person last
/// chose for that harness (nil for the harness's own), and whether it signs in inside instead of
/// with the person's stored key.
public struct ChatAgent: Encodable, Equatable, Sendable {
    public let harness: String
    public let mode: String
    public let model: String?
    public let inside: Bool

    public init(harness: String, mode: String, model: String? = nil, inside: Bool) {
        self.harness = harness
        self.mode = mode
        self.model = model
        self.inside = inside
    }
}

/// The chat a workspace opened: the session it is.
public struct ChatOpened: Decodable, Equatable, Sendable {
    public let session: String
}

/// A message the chat took: the seq it was logged at, and whether it waits for the open turn's end.
public struct ChatSent: Decodable, Equatable, Sendable {
    public let seq: Int64
    public let queued: Bool
}

/// What a chat logged for an answer or a change of mode or model: its seq.
public struct ChatLogged: Decodable, Equatable, Sendable {
    public let seq: Int64
}

/// Whether the chat's open turn is stopping.
public struct ChatStopping: Decodable, Equatable, Sendable {
    public let stopping: Bool
}

/// What a person answers a request of their agent with: allow it, allow it always, deny it with
/// their words or none, or answer a question, each of its questions by its text.
public enum ChatAnswer: Encodable, Equatable, Sendable {
    case allow
    case allowAlways
    case deny(String?)
    case answer([String: Given])

    /// One question's answer: labels of its own choices, or the person's own words; sent as WIRE.md
    /// 4c says, `{ chosen: [label] }` or `{ own: text }`, never both.
    public enum Given: Encodable, Equatable, Sendable {
        case chosen([String])
        case own(String)

        private enum CodingKeys: String, CodingKey {
            case chosen, own
        }

        public func encode(to encoder: any Encoder) throws {
            var given = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .chosen(labels): try given.encode(labels, forKey: .chosen)
            case let .own(words): try given.encode(words, forKey: .own)
            }
        }
    }

    public var decision: ChatDecision {
        switch self {
        case .allow: .allow
        case .allowAlways: .allowAlways
        case .deny: .deny
        case .answer: .answer
        }
    }

    private enum CodingKeys: String, CodingKey {
        case decision, message, answers
    }

    public func encode(to encoder: any Encoder) throws {
        var answer = encoder.container(keyedBy: CodingKeys.self)
        try answer.encode(decision, forKey: .decision)
        switch self {
        case let .deny(words): try answer.encodeIfPresent(words, forKey: .message)
        case let .answer(answers): try answer.encode(answers, forKey: .answers)
        case .allow, .allowAlways: break
        }
    }
}

extension Route {
    package static func session(_ id: String) -> [String] {
        ["v1", "sessions", id]
    }

    package static func chat(_ session: String) -> [String] {
        Self.session(session) + ["chat"]
    }
}

extension Endpoint where Response == ChatOpened {
    /// Opens a chat with `agent` in workspace `workspace` of `project`, the caller's own.
    public static func openChat(_ agent: ChatAgent, workspace: String, project: String) throws(SailError) -> Self {
        Self(.post, Route.workspace(workspace, project: project) + ["chats"], body: try SailJSON.encode(agent))
    }
}

extension Endpoint where Response == ChatSent {
    /// Says `text` in the caller's chat `session`, with the files uploaded to it and stored at
    /// `attachments`: the key is written only when there are some.
    public static func send(_ text: String, attachments: [String] = [], chat session: String) throws(SailError) -> Self {
        Self(.post, Route.chat(session) + ["messages"], body: try SailJSON.encode(MessageSent(text: text, attachments: attachments.isEmpty ? nil : attachments)))
    }
}

private struct MessageSent: Encodable {
    let text: String
    let attachments: [String]?
}

extension Endpoint where Response == ChatPage {
    /// The items of the caller's chat `session` after `seq`, held by the server until there is one.
    public static func chat(_ session: String, after seq: Int64) -> Self {
        Self(.get, Route.chat(session), query: [("after", String(seq))])
    }
}

extension Endpoint where Response == ChatLogged {
    /// Answers the request `request` of the caller's chat `session` with `answer`.
    public static func answer(_ request: String, chat session: String, with answer: ChatAnswer) throws(SailError) -> Self {
        Self(.post, Route.chat(session) + ["requests", request], body: try SailJSON.encode(answer))
    }

    /// Puts the caller's chat `session` in `mode`, one of its harness's chat modes, between turns.
    public static func setMode(_ mode: String, chat session: String) throws(SailError) -> Self {
        Self(.put, Route.chat(session) + ["mode"], body: try SailJSON.encode(["mode": mode]))
    }

    /// Puts the caller's chat `session` on `model`, one its harness listed for it, between turns.
    public static func setModel(_ model: String, chat session: String) throws(SailError) -> Self {
        Self(.put, Route.chat(session) + ["model"], body: try SailJSON.encode(["model": model]))
    }
}

extension Endpoint where Response == ChatStopping {
    /// Stops the open turn of the caller's chat `session`.
    public static func interrupt(chat session: String) -> Self {
        Self(.post, Route.chat(session), action: "interrupt")
    }
}

extension Endpoint where Response == NoContent {
    /// Ends the caller's chat `session`: its process and the chat, for good.
    public static func endChat(_ session: String) -> Self {
        Self(.post, Route.session(session), action: "end")
    }
}
