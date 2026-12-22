/// A notification the phone has delivered, by the identifier the system holds it under (the server's collapse id) and what it carried.
public struct DeliveredNotice: Equatable, Sendable {
    public let identifier: String
    public let payload: PushPayload?

    public init(identifier: String, payload: PushPayload?) {
        self.identifier = identifier
        self.payload = payload
    }
}

/// Which delivered notifications the server has taken back, for the phone to remove: iOS removes none by itself for a silent push.
public enum PushWithdrawal {
    /// Those a silent push of kind `withdraw` names: the one under its collapse id, any of the same inbox item, and those of the same
    /// terminal session of the same thread. Never by thread alone: another item of the thread may still need the person.
    public static func identifiers(withdrawn payload: PushPayload, among delivered: [DeliveredNotice]) -> [String] {
        delivered.filter { notice in
            if let collapse = payload.collapseID, notice.identifier == collapse { return true }
            guard let held = notice.payload else { return false }
            if let inbox = payload.inboxID, held.inboxID == inbox { return true }
            if let session = payload.sessionID, held.sessionID == session, held.threadID == payload.threadID { return true }
            return false
        }.map(\.identifier)
    }

    /// Those of inbox items that are no longer open, given the ids of every item that is: what the phone finds out on coming to the front
    /// for a silent push it was never woken for.
    public static func identifiers(closed open: Set<String>, among delivered: [DeliveredNotice]) -> [String] {
        delivered.filter { notice in
            guard let inbox = notice.payload?.inboxID else { return false }
            return !open.contains(inbox)
        }.map(\.identifier)
    }
}
