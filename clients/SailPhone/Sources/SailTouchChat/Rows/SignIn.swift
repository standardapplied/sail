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

/// Signing the person in to a harness, from wherever a row offers it (People and agents, a note that their sign-in ended): the one
/// door every row uses. A harness the server drives a sign-in of (`sign_in_flow` `paste_code` or `device_code`, WIRE.md 4zk) is signed
/// in to on a sheet over the place that asked (``GuidedSignIns``), never a terminal; any other (`terminal`, none, or one this app does not
/// know) is asked for a sign-in terminal (WIRE.md 4u), which is opened where the person's terminals are and shown, if the place that
/// asked still shows. One sign-in of a harness at a time: while one is open, every place offers its way back to it. What was refused is
/// said where it was asked (by harness and thread, none for People and agents). The app keeps them; a screen alone (a preview, a test)
/// has none, and offers no Sign in.
@MainActor
public protocol AgentSignIns: AnyObject {
    /// Where the sign-in to `harness` stands for the place over thread `thread` (none for People and agents).
    func standing(of harness: String, in thread: String?) -> SignInStanding?
    /// Signs the person in to `harness` (called `named`), in thread `thread`'s computer where it names one: on a sheet over `host`
    /// where the server drives its sign-in, or the one up shown again; else in a terminal, or back to the one open, and once it is
    /// open, only if the place that asked `still` shows, `opened` is told (a sheet goes) and the terminal is shown; else it waits,
    /// open, for the person to come back to it.
    func signIn(
        to harness: String, named: String, thread: String?, host: SignInHost, still: @escaping @MainActor () -> Bool, opened: @escaping @MainActor () -> Void
    )
    /// The sign-ins the server drives, which a host shows on its sheet (``View/guidedSignIns(_:)``); none where the app offers none.
    var guided: GuidedSignIns? { get }
}

public extension AgentSignIns {
    var guided: GuidedSignIns? {
        nil
    }
}

/// Where a sign-in's sheet stands: over the app (a thread's note), or over a sheet that offered it (People and agents), which a sheet
/// over the app could not stand on. Each host shows only the sheets asked from it.
public struct SignInHost: Hashable, Sendable {
    let name: String

    public init(_ name: String) {
        self.name = name
    }

    /// Over the app itself.
    public static let app = SignInHost("app")
}

public extension EnvironmentValues {
    /// The app's sign-ins to harnesses, where a screen may offer one; nil where it is shown alone.
    @Entry var agentSignIns: (any AgentSignIns)?
    /// Where a Sign in pressed here shows its sheet: over the app, unless a sheet that hosts its own says otherwise.
    @Entry var signInHost: SignInHost = .app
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

/// Sign in, at the end of a row: signs in to `harness` (``AgentSignIns``), on a sheet over the place's host or in a terminal; busy
/// while a terminal is on its way, Open while one is open (back to it), Try again once this place's was refused or not answered (why
/// is said by ``SignInLine``). Nothing where the app offers no sign-ins.
public struct SignInButton: View {
    let harness: String
    let named: String
    let thread: String?
    let still: StillShown
    let opened: @MainActor () -> Void
    @Environment(\.agentSignIns) private var signIns
    @Environment(\.signInHost) private var host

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
                signIns.signIn(to: harness, named: named, thread: thread, host: host, still: { [still] in still.shown }, opened: opened)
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
