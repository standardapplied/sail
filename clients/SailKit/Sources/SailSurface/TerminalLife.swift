import SailAPI
import SailDesign
import SailTerminal

/// What a person is told of a terminal's connection, in its own place over its screen (DESIGN-SYSTEM.md section 3.3, Attach,
/// reconnecting, splits, and section 6, a terminal's life): the one decision the Mac's pane and the phone's screen draw from, so
/// both say the same words at the same moments. How each draws it is theirs.
///
/// A first attach is the ground and then the loader (``AttachLoader``); a lost connection keeps the last screen under a wash and
/// says so in a card once ``Look/Timing/skeletonDelay`` passed; where a session is parked, ended or could not be opened, the card
/// says why and what helps.
public enum TerminalLife: Equatable, Sendable {
    /// The first connection is under way, or the session is not held yet.
    case connecting
    case live
    /// The connection dropped and is made again.
    case reconnecting
    /// So many attempts failed that it waits to be asked: the last failure, in words.
    case parked(String)
    case ended(SessionEnd)
    /// Detached on purpose, the session living on at its host: nothing is said, and the screen takes no keys.
    case closed
    /// It could not be opened or reached before a session began: why, in words, and asking again may mend it.
    case failed(String)

    /// What a session in `phase` is.
    public init(_ phase: SessionPhase) {
        switch phase {
        case .connecting: self = .connecting
        case .attached: self = .live
        case .reconnecting: self = .reconnecting
        case let .parked(reason): self = .parked(reason)
        case .detached, .ended(.closed): self = .closed
        case let .ended(end): self = .ended(end)
        }
    }

    /// Whether the screen takes keys: not once the session is over, nor while it waits to be asked again.
    public var takesKeys: Bool {
        switch self {
        case .connecting, .live, .reconnecting: true
        case .parked, .ended, .closed, .failed: false
        }
    }

    /// Whether the terminal's ground covers the screen and says where it connects (``AttachLoader``).
    public var loads: Bool {
        self == .connecting
    }

    /// Whether the last screen stands under the lost wash (``Look/reconnectDim``).
    public var washes: Bool {
        self == .reconnecting
    }

    /// How long, from the moment it began, it says nothing: a drop shorter than ``Look/Timing/skeletonDelay`` shows nothing at all.
    public var quiet: Double {
        self == .reconnecting ? Look.Timing.skeletonDelay : 0
    }

    /// What it offers where asking again may mend it.
    public enum Offer: Equatable, Sendable {
        case reconnectNow, openAgain, tryAgain

        public var title: String {
            switch self {
            case .reconnectNow: RunnerLine.reconnectNow
            case .openAgain: RunnerLine.openAgain
            case .tryAgain: Said.tryAgain
            }
        }
    }

    /// The card over the screen: its words, its tone, whether the wait is said with typed dots after them, and what it offers.
    public struct Card: Equatable, Sendable {
        public let said: String
        public let tone: BannerTone
        public let typing: Bool
        public let offer: Offer?

        public init(said: String, tone: BannerTone, typing: Bool, offer: Offer?) {
            self.said = said
            self.tone = tone
            self.typing = typing
            self.offer = offer
        }
    }

    /// The card a terminal of the workspace a person reads as `label` shows, once ``quiet`` passed; nil where it shows none.
    public func card(in label: String) -> Card? {
        switch self {
        case .connecting, .live, .closed:
            nil
        case .reconnecting:
            Card(said: RunnerLine.reconnectingWords(to: label), tone: .info, typing: true, offer: .reconnectNow)
        case let .parked(reason):
            Card(said: Said.sentence(reason.isEmpty ? "the terminal could not be reached" : reason), tone: .warning, typing: false, offer: .reconnectNow)
        case let .ended(end):
            RunnerLine.of(.ended(end), in: label).map { Card(said: $0.said, tone: .warning, typing: false, offer: Self.offer(after: end)) }
        case let .failed(why):
            Card(said: Said.sentence(why), tone: .warning, typing: false, offer: .tryAgain)
        }
    }

    /// An end that a new ticket can mend (it ended, or the runner restarted) offers to open it again; one that needs more than that
    /// (a sign-in, a refusal) says why and offers nothing.
    private static func offer(after end: SessionEnd) -> Offer? {
        switch end {
        case .hostRestarted, .ended: .openAgain
        default: nil
        }
    }
}
