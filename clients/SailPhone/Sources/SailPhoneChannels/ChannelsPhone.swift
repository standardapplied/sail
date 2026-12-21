import SailAPI
import SailPhoneSession
import SailPhoneShell
import SwiftUI

/// What the channels feature hands the app: the closures of ``LiveScreens/Destinations`` for Home, a channel, a thread, a sub-thread,
/// a new thread and the side column's channels section. The Inbox's and Terminals' are other features'; the app sets them on the value this returns.
///
///     var destinations = ChannelsPhone.destinations(shell: app.shell)
///     destinations.inbox = { ... }
public enum ChannelsPhone {
    @MainActor
    public static func destinations(shell: PhoneShellModel) -> LiveScreens.Destinations {
        var destinations = LiveScreens.Destinations()
        destinations.home = { context in AnyView(HomeScreen(shell: shell, session: context.session)) }
        destinations.channel = { channel, context in AnyView(ChannelScreenView(session: context.session, channel: channel)) }
        destinations.thread = { id, context in AnyView(ThreadScreenView(session: context.session, thread: id)) }
        destinations.subthread = { id, context in AnyView(ThreadScreenView(session: context.session, thread: id, fromParent: true)) }
        destinations.newThread = { channel, context in
            AnyView(NewThreadView(session: context.session, channel: channel) { shell.select(.thread($0)) })
        }
        destinations.channels = { shell, context in AnyView(ChannelsSection(shell: shell, session: context.session)) }
        return destinations
    }
}
