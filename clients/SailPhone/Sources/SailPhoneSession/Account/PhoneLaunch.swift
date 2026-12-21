import Foundation
import SailPhoneShell

/// What the launch arguments ask of the app. With none, the app is the real one. The demo plays the server's recorded wire
/// (``DemoServer``) so every screen can be seen with no server:
///
///     -fake                       the real app, signed in, on the recorded wire
///     -fake-signed-out            the real app, signed out: sign-in runs against the recorded wire
///     -fake-health ok|hangs|down|notSail   how the demo server answers its health check (default ok)
///     -address TEXT               the server address typed in the sign-in's field
///     -continue                   presses Continue once the sign-in shows (with -address)
///     -place NAME                 opens at home, inbox, terminals, terminal:ID (a terminal's screen), account, channel:NAME, thread:ID,
///                                 thread:ID/SUB (a sub-thread over its thread), newthread or newthread:CHANNEL
///     -fake-inbox full|empty|failed   what the demo's inbox holds: every kind of item, none, or a server that cannot read it
///     -chat-lines N               the demo holds a thread of N lines (-place thread:00000000-0000-7000-8000-000000000999)
///     -fake-stream                an agent says words in the first thread's open turn, as it streams
///     -fake-recents               the demo's drawer lists places the person last opened (with -fake)
///     -home-scrolled              Home starts at the end of its list, for a frame of the last row over the tab bar
///     -drawer                     opens with the drawer out (a compact width)
public struct PhoneLaunch: Equatable, Sendable {
    public var fake = false
    public var signedOut = false
    public var health = DemoServer.Health.ok
    public var address: String?
    public var pressContinue = false
    public var place: Place?
    public var drawer = false
    /// `-fake-recents`: the demo lists places last opened in the drawer's Recent.
    public var recents = false
    /// `-home-scrolled`: Home starts at the end of its list.
    public var homeScrolled = false
    /// The launch arguments of this process, read once.
    public static let current = PhoneLaunch()
    public var inbox = DemoInbox.Mode.full
    /// `-chat-lines N`: the demo holds a long thread of N lines in the first channel (`thread:` names it).
    public var chatLines = 0
    /// `-fake-stream`: an agent says words in the first thread's open turn, as the server streams them.
    public var streamsWords = false

    /// A place by what the launch can name before anything is read: a channel is named, not identified.
    public enum Place: Equatable, Sendable {
        case destination(PhoneDestination)
        case channel(named: String)
        /// A sub-thread, by its id, pushed over the thread it was spawned by.
        case subthread(of: String, String)
        /// A new thread, in the channel with this name where one is named.
        case newThread(inChannelNamed: String?)
    }

    public init(arguments: [String] = CommandLine.arguments) {
        var arguments = arguments.makeIterator()
        while let argument = arguments.next() {
            switch argument {
            case "-fake": fake = true
            case "-fake-signed-out": fake = true; signedOut = true
            case "-fake-health": health = arguments.next().flatMap(DemoServer.Health.init(rawValue:)) ?? .ok
            case "-address": address = arguments.next()
            case "-continue": pressContinue = true
            case "-drawer": drawer = true
            case "-fake-recents": recents = true
            case "-home-scrolled": homeScrolled = true
            case "-fake-inbox": inbox = arguments.next().flatMap(DemoInbox.Mode.init(rawValue:)) ?? .full
            case "-chat-lines": chatLines = arguments.next().flatMap(Int.init) ?? 0
            case "-fake-stream": streamsWords = true
            case "-place": place = arguments.next().flatMap(Self.place)
            default: break
            }
        }
    }

    static func place(_ name: String) -> Place? {
        switch name {
        case "home": .destination(.home)
        case "inbox": .destination(.inbox)
        case "terminals": .destination(.terminals)
        case "account": .destination(.account)
        case "newthread": .newThread(inChannelNamed: nil)
        case _ where name.hasPrefix("terminal:"): .destination(.terminals)
        default:
            if name.hasPrefix("channel:") { .channel(named: String(name.dropFirst("channel:".count))) }
            else if name.hasPrefix("thread:") { thread(String(name.dropFirst("thread:".count))) }
            else if name.hasPrefix("newthread:") { .newThread(inChannelNamed: String(name.dropFirst("newthread:".count))) }
            else { nil }
        }
    }

    /// `thread:ID` is a thread; `thread:ID/SUB`, a sub-thread of it pushed over it.
    private static func thread(_ ids: String) -> Place {
        let parts = ids.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return .destination(.thread(ids)) }
        return .subthread(of: parts[0], parts[1])
    }
}
