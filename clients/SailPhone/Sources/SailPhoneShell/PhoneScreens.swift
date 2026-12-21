import SailAPI
import SwiftUI

/// What fills the shell's page: the one seam a feature builder works at. The shell asks for the screen of a destination and for the
/// sign-in; it holds no knowledge of what either is. A screen is the root of its own place (the shell wraps it in a navigation stack
/// and puts the drawer's button in its bar), so it pushes what it opens with `NavigationLink` and `.navigationDestination`.
///
/// The side column's channels section is a seam too: ``channels(model:me:)`` is what stands under the Channels head, the head
/// included, so the shell stays ignorant of channels' threads. Left alone it is the person's channels, bare.
@MainActor
public protocol PhoneScreens {
    associatedtype Screen: View
    associatedtype SignIn: View
    associatedtype Channels: View = BareChannels

    @ViewBuilder func screen(for destination: PhoneDestination, me: Me) -> Screen
    @ViewBuilder func signIn(model: PhoneShellModel) -> SignIn
    /// The channels section of the side column: its head and its rows. It is drawn in a lazy stack, so its rows are laid out as
    /// they come into view.
    @ViewBuilder func channels(model: PhoneShellModel, me: Me) -> Channels
}

public extension PhoneScreens where Channels == BareChannels {
    func channels(model: PhoneShellModel, me: Me) -> BareChannels {
        BareChannels(model: model, me: me)
    }
}
