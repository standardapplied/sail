import SailPanels
import SailPhoneShell

public extension PushPayload {
    /// Where the person lands on opening the notification: the terminal that wants them, else the thread it is about, else the Inbox.
    var destination: PhoneDestination {
        if kind == .terminalAttention, let sessionID, let threadID { return .terminal(CloudTerminalsModel.id(thread: threadID, session: sessionID)) }
        if let threadID { return .thread(threadID) }
        return .inbox
    }
}
