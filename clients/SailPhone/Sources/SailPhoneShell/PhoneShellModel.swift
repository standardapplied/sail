import Observation
import SailAPI

/// What the shell shows and where the person is: signed out, or signed in as `Me` with a place chosen and, on a phone, the side
/// column's drawer open or shut. A model of the shell alone: what a destination holds is the destination's.
@MainActor @Observable
public final class PhoneShellModel {
    public enum Phase: Equatable, Sendable {
        case signedOut
        case signedIn(Me)
    }

    public private(set) var phase: Phase
    public private(set) var selection: PhoneDestination
    /// Whether the side column is drawn over the page, as a phone's compact width draws it. A regular width has the column always.
    public private(set) var isDrawerOpen = false
    /// How many terminals want the person (a bell, a program blocked, one that failed): the count on the drawer's Terminals row, told by
    /// the Terminals destination, which holds the list.
    public private(set) var terminalsNeedYou = 0

    public init(phase: Phase = .signedOut, selection: PhoneDestination = .inbox) {
        self.phase = phase
        self.selection = .inbox
        if case .signedIn = phase { select(selection) }
    }

    /// Who is signed in, nil while nobody is.
    public var me: Me? {
        if case let .signedIn(me) = phase { me } else { nil }
    }

    /// The channel the place is, nil where it is not one.
    public var channel: Channel? {
        guard case let .channel(id) = selection else { return nil }
        return me?.channels.first { $0.id == id }
    }

    /// What names the place in the page's bar: a channel by its name, any other place by its own words.
    public var title: String {
        channel.map { "# " + $0.name } ?? selection.title
    }

    /// Signs in, or takes a fresher `me` of one already signed in: a place that is no longer there (a channel left) gives way to the Inbox.
    public func signedIn(_ me: Me) {
        phase = .signedIn(me)
        if !exists(selection) { selection = .inbox }
    }

    public func setTerminalsNeedYou(_ count: Int) {
        terminalsNeedYou = max(0, count)
    }

    public func signOut() {
        terminalsNeedYou = 0
        phase = .signedOut
        selection = .inbox
        isDrawerOpen = false
    }

    /// Goes to `destination`, which puts the drawer away: a place chosen is a place to look at. Nothing happens for a place that is not
    /// there (a channel the person is not in) or while signed out.
    public func select(_ destination: PhoneDestination) {
        guard exists(destination) else { return }
        selection = destination
        isDrawerOpen = false
    }

    public func openDrawer() {
        guard me != nil else { return }
        isDrawerOpen = true
    }

    public func closeDrawer() {
        isDrawerOpen = false
    }

    public func setDrawer(open: Bool) {
        open ? openDrawer() : closeDrawer()
    }

    private func exists(_ destination: PhoneDestination) -> Bool {
        guard let me else { return false }
        switch destination {
        case let .channel(id), let .newThread(channel: id?): return me.channels.contains { $0.id == id }
        default: return true
        }
    }
}
