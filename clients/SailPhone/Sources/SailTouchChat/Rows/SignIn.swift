import SailDesign
import SailTouchLook
import SwiftUI

/// Where a sign-in to a harness stands for the place that offers it: its terminal on its way; a sign-in of that harness open now
/// (asked from any place: one at a time), which the place returns to; the server's refusal of what this place asked, in its words; or
/// no answer, which asking again may mend. None before it is asked, and once its terminal ended or was closed.
public enum SignInStanding: Equatable, Sendable {
    case asking
    case open
    case refused(String)
    case unanswered(String)

    /// What is said under the row in the error ink: why it did not open; nil otherwise.
    public var why: String? {
        switch self {
        case .asking, .open: nil
        case let .refused(words), let .unanswered(words): words
        }
    }
}

/// Signing the person in to a harness, from wherever a row offers it (People and agents, a note that their sign-in ended): the server
/// is asked for a sign-in terminal (WIRE.md 4u), which is opened where the person's terminals are and shown, if the place that asked
/// still shows. One sign-in of a harness at a time: while one is open, every place offers its way back to it. What was refused is said
/// where it was asked (by harness and thread, none for People and agents). The app's terminals keep it; a screen alone (a preview, a
/// test) has none, and offers no Sign in.
@MainActor
public protocol AgentSignIns: AnyObject {
    /// Where the sign-in to `harness` stands for the place over thread `thread` (none for People and agents).
    func standing(of harness: String, in thread: String?) -> SignInStanding?
    /// Asks for a terminal signing the person in to `harness` (called `named`), in thread `thread`'s computer where it names one, or
    /// returns to the one open. Once it is open, and only if the place that asked `still` shows, `opened` is told (a sheet goes) and
    /// the terminal is shown; else it waits, open, for the person to come back to it.
    func signIn(to harness: String, named: String, thread: String?, still: @escaping @MainActor () -> Bool, opened: @escaping @MainActor () -> Void)
}

public extension EnvironmentValues {
    /// The app's sign-ins to harnesses, where a screen may offer one; nil where it is shown alone.
    @Entry var agentSignIns: (any AgentSignIns)?
}

/// Whether a place that asked for a sign-in still shows: told by the place as it comes and goes (a sheet up, a thread on top), read
/// when the answer comes, so a late answer never takes the person from where they went. Read and written on the main actor alone.
public final class StillShown {
    public var shown = true

    public init() {}
}

/// The words of a sign-in to a harness, each once.
public enum SignInWords {
    public static let signIn = "Sign in", tryAgain = "Try again", open = "Open", signingIn = "Signing in"

    /// What its terminal is called: "Sign in to Claude Code".
    public static func terminal(_ named: String) -> String {
        "Sign in to " + named
    }

    /// What its button says where it stands.
    public static func button(_ standing: SignInStanding?) -> String {
        switch standing {
        case .open?: open
        case .refused?, .unanswered?: tryAgain
        case .asking?, nil: signIn
        }
    }

    /// Its button to VoiceOver, the word in progress while it is: "Sign in to Claude Code", "Signing in to Codex", "Open the sign-in
    /// to Codex", "Try again, Sign in to Codex".
    public static func spoken(_ named: String, standing: SignInStanding?) -> String {
        switch standing {
        case .asking?: signingIn + " to " + named
        case .open?: "Open the sign-in to " + named
        case .refused?, .unanswered?: tryAgain + ", " + terminal(named)
        case nil: terminal(named)
        }
    }
}

/// Sign in, at the end of a row: asks for the sign-in terminal of `harness`; busy while it is on its way, Open while one is open (back
/// to it), Try again once this place's was refused or not answered (why is said by ``SignInLine``). Nothing where the app offers no
/// sign-ins.
public struct SignInButton: View {
    let harness: String
    let named: String
    let thread: String?
    let still: StillShown
    let opened: @MainActor () -> Void
    @Environment(\.agentSignIns) private var signIns

    public init(harness: String, named: String, thread: String? = nil, still: StillShown, opened: @escaping @MainActor () -> Void = {}) {
        self.harness = harness
        self.named = named
        self.thread = thread
        self.still = still
        self.opened = opened
    }

    public var body: some View {
        if let signIns {
            let standing = signIns.standing(of: harness, in: thread)
            RowButton(SignInWords.button(standing), busy: standing == .asking) {
                signIns.signIn(to: harness, named: named, thread: thread, still: { [still] in still.shown }, opened: opened)
            }
            .accessibilityLabel(SignInWords.spoken(named, standing: standing))
            .accessibilityIdentifier("sign-in-\(harness)")
        }
    }
}

/// What a row says of the sign-in to `harness` asked from its place: that one is open, in the secondary ink; why it did not open, in
/// the server's words or the network's, in the error ink; nothing otherwise.
public struct SignInLine: View {
    let harness: String
    let thread: String?
    @Environment(\.agentSignIns) private var signIns
    @Environment(\.look) private var look

    public init(harness: String, thread: String? = nil) {
        self.harness = harness
        self.thread = thread
    }

    public var body: some View {
        switch signIns?.standing(of: harness, in: thread) {
        case .open?:
            Text(SignInWords.signingIn).sailText(.small).foregroundStyle(Color(look.textSecondary))
        case let standing?:
            if let why = standing.why {
                Text(why).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
            }
        case nil:
            EmptyView()
        }
    }
}
