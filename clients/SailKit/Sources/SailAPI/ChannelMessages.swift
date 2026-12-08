import Foundation

/// A message of a thread. `seq` counts inside its thread and has no holes, the same for everyone
/// who can see it.
public struct ChannelMessage: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let clientID: ClientID?
    public let threadID: String
    public let seq: Int
    public let author: String
    public let at: Date
    public let kind: Open<Kind>
    public let text: String?

    public init(
        id: String, clientID: ClientID? = nil, threadID: String, seq: Int, author: String, at: Date, kind: Open<Kind>,
        text: String? = nil
    ) {
        self.id = id
        self.clientID = clientID
        self.threadID = threadID
        self.seq = seq
        self.author = author
        self.at = at
        self.kind = kind
        self.text = text
    }

    public enum Kind: String, CaseIterable, Sendable {
        case text, steps, ask, answer, note
    }

    private enum CodingKeys: String, CodingKey {
        case id, seq, author, at, kind, text
        case clientID = "client_id"
        case threadID = "thread_id"
    }
}

/// A page of a thread's messages, newest first.
public struct MessagePage: Codable, Equatable, Sendable {
    public let messages: [ChannelMessage]

    public init(messages: [ChannelMessage]) {
        self.messages = messages
    }
}

/// What a reply does to an agent's open turn.
public enum Delivery: String, CaseIterable, Sendable, Codable {
    /// Stops the turn and gives the agent the reply.
    case now
    /// Waits for the agent to finish its step.
    case afterThisStep = "after_this_step"
}

private struct NewMessage: Encodable {
    let clientID: ClientID
    let text: String
    let when: Delivery

    private enum CodingKeys: String, CodingKey {
        case text, when
        case clientID = "client_id"
    }
}

extension Route {
    package static func messages(thread id: String) -> [String] {
        thread(id) + ["messages"]
    }
}

extension Endpoint where Response == MessagePage {
    /// A page of `thread`'s messages: the newest, or those before message `beforeSeq`.
    public static func messages(thread id: String, beforeSeq: Int? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.messages(thread: id), query: [("before_seq", beforeSeq.map(String.init)), ("limit", limit.map(String.init))])
    }
}

extension Endpoint where Response == ChannelMessage {
    /// A reply in `thread`. Send it again after a failure with the same `clientID` and text, and
    /// it is stored once: the server answers the message it already made.
    public static func postMessage(
        _ text: String, thread id: String, clientID: ClientID, when: Delivery
    ) throws(SailError) -> Self {
        Self(.post, Route.messages(thread: id), body: try SailJSON.encode(NewMessage(clientID: clientID, text: text, when: when)))
    }
}
