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
#endif
