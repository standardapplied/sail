import SailDesign
import SailTouchLook
import SwiftUI

/// Where a person's sign-in to a harness, asked from a row, stands: its terminal on its way, the server's refusal in its words, or no
/// answer, which asking again may mend. None once its terminal is open (or before it is asked).
public enum SignInStanding: Equatable, Sendable {
    case asking
    case refused(String)
    case unanswered(String)

    /// What is said under the row; nil while it is on its way.
    public var why: String? {
        switch self {
        case .asking: nil
        case let .refused(words), let .unanswered(words): words
        }
    }
}

/// Signing the person in to a harness, from wherever a row offers it (People and agents, a note that their sign-in ended): the server
/// is asked for a sign-in terminal (WIRE.md 4u), which is opened where the person's terminals are and shown. One sign-in of a harness
/// at a time; where it stands is said by harness, the same wherever it was asked. The app's terminals keep it; a screen alone (a
/// preview, a test) has none, and offers no Sign in.
@MainActor
public protocol AgentSignIns: AnyObject {
    /// Where the sign-in to `harness` asked last stands; nil where none was asked or its terminal is open.
    func standing(of harness: String) -> SignInStanding?
    /// Asks for a terminal signing the person in to `harness` (called `named`), in thread `thread`'s computer where it names one; once
    /// it is open, `opened` is told (a sheet goes) and the terminal is shown.
    func signIn(to harness: String, named: String, thread: String?, opened: @escaping @MainActor () -> Void)
}

public extension EnvironmentValues {
    /// The app's sign-ins to harnesses, where a screen may offer one; nil where it is shown alone.
    @Entry var agentSignIns: (any AgentSignIns)?
}

/// The words of a sign-in to a harness, each once.
public enum SignInWords {
    public static let signIn = "Sign in", tryAgain = "Try again"

    /// What its terminal is called: "Sign in to Claude Code".
    public static func terminal(_ named: String) -> String {
        "Sign in to " + named
    }

    /// Its button to VoiceOver: "Sign in to Claude Code".
    public static func spoken(_ named: String, standing: SignInStanding?) -> String {
        standing?.why == nil ? terminal(named) : tryAgain + ", " + terminal(named)
    }
}

/// Sign in, at the end of a row: asks for the sign-in terminal of `harness`; busy while it is on its way, Try again once it was refused
/// or not answered (why is said by ``SignInWhy``). Nothing where the app offers no sign-ins.
public struct SignInButton: View {
    let harness: String
    let named: String
    let thread: String?
    let opened: @MainActor () -> Void
    @Environment(\.agentSignIns) private var signIns

    public init(harness: String, named: String, thread: String? = nil, opened: @escaping @MainActor () -> Void = {}) {
        self.harness = harness
        self.named = named
        self.thread = thread
        self.opened = opened
    }

    public var body: some View {
        if let signIns {
            let standing = signIns.standing(of: harness)
            RowButton(standing?.why == nil ? SignInWords.signIn : SignInWords.tryAgain, busy: standing == .asking) {
                signIns.signIn(to: harness, named: named, thread: thread, opened: opened)
            }
            .accessibilityLabel(SignInWords.spoken(named, standing: standing))
            .accessibilityIdentifier("sign-in-\(harness)")
        }
    }
}

/// Why the sign-in to `harness` asked last did not open, in the server's words or the network's, in the error ink; nothing otherwise.
public struct SignInWhy: View {
    let harness: String
    @Environment(\.agentSignIns) private var signIns
    @Environment(\.look) private var look

    public init(harness: String) {
        self.harness = harness
    }

    public var body: some View {
        if let why = signIns?.standing(of: harness)?.why {
            Text(why)
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
