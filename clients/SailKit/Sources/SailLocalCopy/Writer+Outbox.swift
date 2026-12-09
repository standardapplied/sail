#if HAS_SQLITE
import Foundation
import SailAPI

extension Writer {
    /// A message the person sends: kept under `clientID` and shown at once, until the server's
    /// message with that `client_id` takes its place.
    @discardableResult
    public func send(_ text: String, in thread: String, clientID: ClientID, delivery: Delivery, at now: Date) throws -> PendingMessage {
        try database.run(SQL.send, [.text(clientID.rawValue), .text(thread), .text(text), .text(delivery.rawValue), Bind(now)])
        touched(.pending(thread: thread))
        return PendingMessage(clientID: clientID, threadID: thread, text: text, delivery: delivery, at: now, notSent: nil)
    }

    /// The server did not take the message: it stays, marked not sent, with why in words for the
    /// person.
    public func failed(_ clientID: ClientID, because reason: String, in thread: String) throws {
        try database.run(SQL.fail, [.text(clientID.rawValue), .text(reason)])
        touched(.pending(thread: thread))
    }

    /// Sent again: the same `client_id`, so the server stores it once.
    public func retry(_ clientID: ClientID, in thread: String) throws {
        try database.run(SQL.retry, [.text(clientID.rawValue)])
        touched(.pending(thread: thread))
    }

    /// The person gave the message up.
    public func discard(_ clientID: ClientID, in thread: String) throws {
        try database.run(SQL.discard, [.text(clientID.rawValue)])
        touched(.pending(thread: thread))
    }
}

/// A read the person made that the server has not yet answered: kept until it is, so that it is sent again
/// after a failure and after a launch, and the mark it made here is never the only place it exists.
public enum Owed: Equatable, Sendable {
    case thread(String, through: Int)
    /// `upTo` is the cursor the person had read the channel to, which rises with each read they make of it: what an answer
    /// settles is only what it was sent, and every send carries the same one.
    case channel(String, upTo: Int)
}

extension Writer {
    /// The person read `thread` through `seq`: the mark is held and the read is owed to the server.
    public func readOwed(thread id: String, through seq: Int, at cursor: Cursor) throws {
        try readThread(id, through: seq, at: cursor)
        try database.run(SQL.owe, [.text("thread"), .text(id), .int(seq)])
    }

    /// The person read the channel up to `cursor`, the one they held: held, and owed to the server up to it. A read that is
    /// owed already for a later cursor stays what is owed.
    @discardableResult
    public func readOwed(channel id: String, upTo cursor: Cursor) throws -> Owed {
        try readChannel(id, at: cursor, inclusive: true)
        try database.run(SQL.owe, [.text("channel"), .text(id), Bind(cursor)])
        let owed = try database.first(SQL.owedAmount, [.text("channel"), .text(id)]) { $0.int(0) } ?? cursor.value
        return .channel(id, upTo: owed)
    }

    /// The server answered the read: it is owed no more, unless the person has read further since.
    public func settle(_ owed: Owed) throws {
        switch owed {
        case let .thread(id, seq): try database.run(SQL.settle, [.text("thread"), .text(id), .int(seq)])
        case let .channel(id, upTo): try database.run(SQL.settle, [.text("channel"), .text(id), .int(upTo)])
        }
    }
}
#endif
