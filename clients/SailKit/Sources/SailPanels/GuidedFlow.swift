import Foundation
import SailAPI

/// A sign-in to one harness that the server drives (WIRE.md 4zk), as the app holds it while its sheet shows: whom it signs in to, where
/// it stands, and what the person typed. Its page's address, the code shown to enter there, the code pasted and the flow's id are
/// credentials: they are held here alone, never written anywhere, and gone with the flow. Neither it nor any part of it that holds one
/// says one in its description or its reflection, so a test's failure, a dump or a log that prints it says only where it stands.
public struct GuidedFlow: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Where it stands: its page on its way; a code to paste from the page (`paste_code`); a code to enter on the page, approved there
    /// (`device_code`); over, in the server's words, with a sign-in afresh offered; or done.
    public enum Stage: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        case starting
        case pasting(Paste)
        case approving(Device)
        case ended(String)
        case done

        public var description: String {
            switch self {
            case .starting: "starting"
            case let .pasting(paste): "pasting(\(paste))"
            case .approving: "approving"
            case .ended: "ended"
            case .done: "done"
            }
        }

        public var debugDescription: String {
            description
        }

        public var customMirror: Mirror {
            Mirror(self, children: ["stage": description])
        }
    }

    /// A code to paste: the page that gives it, what the server says of the code and of the sign-in, and the code's sending.
    public struct Paste: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public internal(set) var url: String
        public internal(set) var codeHint: String?
        public internal(set) var hint: String?
        /// The code is on its way to the server.
        public internal(set) var sending = false
        /// What is said under the field: the server's refusal of the code, which may be typed again (`422`); that its sending was not
        /// confirmed (``unconfirmedWords``), which offers Try again; or that the server is still checking a code of it.
        public internal(set) var said: Said? {
            didSet { if said != .unconfirmed { why = nil } }
        }
        /// Why its sending was not confirmed, in the server's words, where the server said (`504 sign_in_timed_out`).
        public internal(set) var why: String?

        /// What is said under the field of a sending not confirmed: the server's words where it gave them, else Sail's.
        public var unconfirmedWords: String {
            why ?? GuidedSignInWords.unconfirmed
        }

        /// A code is on its way or being checked: nothing more is sent, and the sheet is not put away by a swipe.
        public var busy: Bool {
            sending || said == .checking
        }

        public var description: String {
            let said = switch said {
            case .refused?: "refused"
            case .unconfirmed?: "unconfirmed"
            case .checking?: "checking"
            case nil: "nothing said"
            }
            return "Paste(\(sending ? "sending" : "at rest"), \(said))"
        }

        public var debugDescription: String {
            description
        }

        public var customMirror: Mirror {
            Mirror(self, children: ["paste": description])
        }
    }

    /// What is said of a code sent.
    public enum Said: Equatable, Sendable {
        case refused(String)
        /// No answer came: the server may have taken it, so the flow is read again before it is sent again.
        case unconfirmed
        /// The server said a code of it is already being checked (`409 sign_in_busy`; an older server's `409 conflict`, read at once
        /// to tell it from a refusal): the flow is read until it says how that went, never said failed meanwhile.
        case checking
    }

    /// A code to enter on the page, which the person approves there.
    public struct Device: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public internal(set) var url: String
        public internal(set) var userCode: String
        public internal(set) var hint: String?

        public var description: String {
            "Device(code held)"
        }

        public var debugDescription: String {
            description
        }

        public var customMirror: Mirror {
            Mirror(self, children: ["device": description])
        }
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
    public internal(set) var expiresAt: Date?
    /// The start that made it: an answer to any other is not this flow's.
    var attempt: Int
    /// A read of it is on its way.
    var reading = false
    /// How many reads found a code the server said it was checking still asked for.
    var checks = 0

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
        "GuidedFlow(\(harness), \(stage)\(opened ? ", opened" : ""), code \(code.isEmpty ? "empty" : "typed"))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["flow": description])
    }
}

/// The words of a sign-in the server drives, each once.
public enum GuidedSignInWords {
    /// What offers one, under the note that the person's sign-in of a harness ended.
    public static let signIn = "Sign in"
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
    /// Said where the server gave a page this app does not open (anything but `https`).
    public static let unopenable = "Sail can’t open that sign-in page."
    /// Said while the server checks a code sent before.
    public static let checking = "Checking the code"
    /// Said where the server failed it and said nothing of why.
    public static let failed = "That sign-in didn’t finish."
    /// The code's field, to VoiceOver.
    public static let codeField = "Code"

    /// The sheet's head: "Sign in to Claude Code".
    public static func head(_ named: String) -> String {
        "Sign in to " + named
    }
}
