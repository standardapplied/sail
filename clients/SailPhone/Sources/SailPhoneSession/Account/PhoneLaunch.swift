import SailAPI
import SailPhoneShell

/// What the one who composes the app asks it to open with. The app itself asks nothing: it opens where the person left it.
public struct PhoneLaunch: Equatable, Sendable {
    /// The server address in the sign-in's field.
    public var address: String?
    /// Continue is pressed once the sign-in shows (with ``address``).
    public var pressContinue: Bool
    /// The sign-in shows this state once it shows, as the steps would leave it: a frame of each.
    public var welcome: Welcome?
    /// The place opened once the person is read.
    public var place: Place?
    /// The drawer is out once the person is read (a compact width).
    public var drawer: Bool
    /// Places the drawer's Recent lists as last opened, newest first.
    public var recents: [Recent]
    /// The launch's drawing mark holds at this part of its cycle: a frame of it.
    public var markHeld: Double?
    /// What Settings shows once it shows: a frame of a step of it.
    public var settings: SettingsLaunch?
    /// A toast shows once the shell is ready, its words and, where there is one, its action's: a frame of it.
    public var toast: String?
    public var toastAction: String?

    /// A place by what can be named before anything is read: a channel is named, not identified.
    public enum Place: Equatable, Sendable {
        case destination(PhoneDestination)
        case channel(named: String)
        /// A sub-thread, by its id, pushed over the thread it was spawned by.
        case subthread(of: String, String)
        /// A new thread, in the channel with this name where one is named.
        case newThread(inChannelNamed: String?)
        /// A page pushed over the place it is opened from: a thread's artifacts over the thread, say.
        case over(PhoneDestination, PhoneDestination)
        /// A company agent's page, by its routine's id, pushed over the Agents page.
        case agent(String)
        /// Pages pushed one over another over the place they are opened from: a folder of a thread's files over its Files, over its
        /// computer, over the thread.
        case pages(PhoneDestination, [PhoneDestination])
    }

    public init(
        address: String? = nil, pressContinue: Bool = false, welcome: Welcome? = nil, place: Place? = nil, drawer: Bool = false, recents: [Recent] = [],
        markHeld: Double? = nil, settings: SettingsLaunch? = nil
    ) {
        self.settings = settings
        self.address = address
        self.pressContinue = pressContinue
        self.welcome = welcome
        self.place = place
        self.drawer = drawer
        self.recents = recents
        self.markHeld = markHeld
    }
}

/// What Settings opens with, for a frame of each of its steps: Sign out's question up, Sign out drawn as its steps leave it while it is
/// under way, or pressed as Settings shows (its refusal, where the device will not forget the session).
public struct SettingsLaunch: Equatable, Sendable {
    public enum SignOut: Equatable, Sendable {
        case asking, underWay, pressed
    }

    public var signOut: SignOut?

    public init(signOut: SignOut? = nil) {
        self.signOut = signOut
    }
}
