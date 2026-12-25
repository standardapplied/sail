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
    }

    public init(address: String? = nil, pressContinue: Bool = false, welcome: Welcome? = nil, place: Place? = nil, drawer: Bool = false, recents: [Recent] = [], markHeld: Double? = nil) {
        self.address = address
        self.pressContinue = pressContinue
        self.welcome = welcome
        self.place = place
        self.drawer = drawer
        self.recents = recents
        self.markHeld = markHeld
    }
}
