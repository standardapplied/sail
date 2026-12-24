import Foundation
import SailAPI

/// A sign-in to one harness that the server drives (WIRE.md 4zk), as the app holds it while its sheet shows: whom it signs in to, where
/// it stands, and what the person typed. Its page's address, the code shown to enter there, the code pasted and the flow's id are
/// credentials: they are held here alone, never written anywhere, and gone with the flow. Its description names none of them, so a
/// test's failure or a log that prints a flow says only where it stands.
public struct GuidedFlow: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Where it stands: its page on its way; a code to paste from the page (`paste_code`); a code to enter on the page, approved there
    /// (`device_code`); over, in the server's words, with a sign-in afresh offered; or done.
    public enum Stage: Equatable, Sendable {
        case starting
        case pasting(Paste)
        case approving(Device)
        case ended(String)
        case done
    }

    /// A code to paste: the page that gives it, what the server says of the code and of the sign-in, and the code's sending.
    public struct Paste: Equatable, Sendable {
        public internal(set) var url: String
        public internal(set) var codeHint: String?
        public internal(set) var hint: String?
        /// The code is on its way to the server.
        public internal(set) var sending = false
        /// What is said under the field: the server's refusal of the code, which may be typed again (`422`), or that its sending
        /// was not confirmed (``GuidedSignInWords/unconfirmed``), which offers Try again.
        public internal(set) var said: Said?
    }

    /// What is said of a code sent.
    public enum Said: Equatable, Sendable {
        case refused(String)
        /// No answer came: the server may have taken it, so the flow is read again before it is sent again.
        case unconfirmed
    }

    /// A code to enter on the page, which the person approves there.
    public struct Device: Equatable, Sendable {
        public internal(set) var url: String
        public internal(set) var userCode: String
        public internal(set) var hint: String?
    }

    public let harness: String
    /// What the app calls the harness: "Claude Code".
    public let named: String
    /// The thread whose computer it runs in, where the place that asked names one.
    public let thread: String?
    public internal(set) var stage: Stage = .starting
    /// What the person typed or pasted into the code's field.
    public internal(set) var code = ""
    /// Whether the person opened its page once: then the code is what is pressed next.
    public internal(set) var opened = false
    /// The server's id of it, once its start is answered.
    var id: String?
    var expiresAt: Date?
    /// The start that made it: an answer to any other is not this flow's.
    var attempt: Int
    /// A read of it is on its way.
    var reading = false

    init(harness: String, named: String, thread: String?, attempt: Int) {
        self.harness = harness
        self.named = named
        self.thread = thread
        self.attempt = attempt
    }

    /// The page to open: the server's, while a code is pasted from it or entered on it.
    public var url: URL? {
        switch stage {
        case let .pasting(paste): URL(string: paste.url)
        case let .approving(device): URL(string: device.url)
        case .starting, .ended, .done: nil
        }
    }

    /// Whether the server still has it open, so leaving it cancels it there.
    var open: Bool {
        switch stage {
        case .pasting, .approving: id != nil
        case .starting, .ended, .done: false
        }
    }

    public var description: String {
        let stage = switch stage {
        case .starting: "starting"
        case let .pasting(paste): paste.sending ? "pasting, sending" : paste.said == .unconfirmed ? "pasting, unconfirmed" : "pasting"
        case .approving: "approving"
        case .ended: "ended"
        case .done: "done"
        }
        return "GuidedFlow(\(harness), \(stage)\(opened ? ", opened" : ""), code \(code.isEmpty ? "empty" : "typed"))"
    }

    public var debugDescription: String {
        description
    }
}

/// The words of a sign-in the server drives, each once.
public enum GuidedSignInWords {
    public static let starting = "Getting your sign-in page"
    public static let paste = "Approve in your browser, then paste the code here."
    public static let device = "Enter this code on the page that opens."
    public static let codePlaceholder = "Paste the code"
    public static let continueInBrowser = "Continue in browser", openAgain = "Open the page again"
    public static let submit = "Submit", submitting = "Submitting", tryAgain = "Try again", startAgain = "Start again", cancel = "Cancel"
    public static let copy = "Copy", copied = "Copied", waiting = "Waiting for approval"
    /// Said where a code's sending was not confirmed: Try again reads the flow before it sends the code again.
    public static let unconfirmed = "Sail couldn’t confirm the code went through."
    /// Said where the server no longer has the flow (`404`).
    public static let gone = "That sign-in ended."
    /// Said where its time ran out and the server could not be asked why.
    public static let expired = "This sign-in expired."
    /// Said where the server failed it and said nothing of why.
    public static let failed = "That sign-in didn’t finish."
    /// The code's field, to VoiceOver.
    public static let codeField = "Code"

    /// The sheet's head: "Sign in to Claude Code".
    public static func head(_ named: String) -> String {
        SignInWords.terminal(named)
    }

    /// The code to enter, to VoiceOver, one character at a time: "Code K E L M ...".
    public static func spoken(code: String) -> String {
        "Code " + code.map(String.init).joined(separator: " ")
    }
}
