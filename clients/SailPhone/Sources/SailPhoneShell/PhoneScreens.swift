import SailAPI
import SwiftUI

/// What fills the shell's page: the one seam a feature builder works at. The shell asks for the screen of a destination and for the
/// sign-in; it holds no knowledge of what either is. A tab's root (Home, Inbox, Terminals) is shown in a navigation stack of the
/// shell's, whose bar has the drawer's button and the tab's large title; a screen opens a page over it by pushing its destination on
/// the shell (`PhoneShellModel/push(_:)`, through `EnvironmentValues/phoneShell`), never by a stack of its own, so the path the shell
/// holds is what is on screen.
///
/// The regular width's side column holds the channels section, a seam too: ``channels(model:me:)`` is what stands under the Channels
/// head, the head included, so the shell stays ignorant of channels' threads. Left alone it is the person's channels, bare. The
/// drawer's Recents is one too (``recents(model:)``), so a feature can say which of its threads are at work; left alone, none is.
@MainActor
public protocol PhoneScreens {
    associatedtype Screen: View
    associatedtype SignIn: View
    associatedtype Channels: View = BareChannels
    associatedtype Empty: View = NothingOpen
    associatedtype Recents: View = DrawerRecents

    @ViewBuilder func screen(for destination: PhoneDestination, me: Me) -> Screen
    @ViewBuilder func signIn(model: PhoneShellModel) -> SignIn
    /// The channels section of the side column: its head and its rows. It is drawn in a lazy stack, so its rows are laid out as
    /// they come into view.
    @ViewBuilder func channels(model: PhoneShellModel, me: Me) -> Channels
    /// What a regular width's detail shows beside the Inbox's or Terminals' list while no page is open: a line that says to choose one.
    @ViewBuilder func empty(for tab: PhoneTab) -> Empty
    /// The drawer's Recents: ``DrawerRecents`` told which of the places are threads at work, which the shell cannot know.
    @ViewBuilder func recents(model: PhoneShellModel) -> Recents
}

public extension PhoneScreens where Recents == DrawerRecents {
    func recents(model: PhoneShellModel) -> DrawerRecents {
        DrawerRecents(model: model)
    }
}

public extension PhoneScreens where Empty == NothingOpen {
    func empty(for _: PhoneTab) -> NothingOpen {
        NothingOpen()
    }
}

public extension PhoneScreens where Channels == BareChannels {
    func channels(model: PhoneShellModel, me: Me) -> BareChannels {
        BareChannels(model: model, me: me)
    }
}
