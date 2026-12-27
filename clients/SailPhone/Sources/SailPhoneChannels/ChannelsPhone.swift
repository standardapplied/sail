import SailAPI
import SailPhoneSession
import SailPhoneShell
import SwiftUI

/// What the channels feature hands the app: the closures of ``LiveScreens/Destinations`` for Home, a channel, a thread, a sub-thread,
/// a new thread, Search, every thread at work or unread, the threads opened last, artifacts, the side column's channels section and the drawer's Recents. The Inbox's and Terminals' are other features'; the app sets them on the value this returns.
///
///     var destinations = ChannelsPhone.destinations(shell: app.shell)
///     destinations.inbox = { ... }
///
/// `launch` is what the one who composes the app asks the screens to open with: nothing, for the app itself.
public enum ChannelsPhone {
    @MainActor
    /// `files` reaches each thread's files for its `@` list; none, the list offers none.
    public static func destinations(shell: PhoneShellModel, launch: ChannelsLaunch = ChannelsLaunch(), files: ThreadFilesReach? = nil) -> LiveScreens.Destinations {
        var destinations = LiveScreens.Destinations()
        destinations.home = { context in AnyView(HomeScreen(shell: shell, session: context.session, atEnd: launch.homeScrolled, folded: launch.homeFolded, newChannelLaunch: launch.newChannel)) }
        destinations.channel = { channel, context in AnyView(ChannelScreenView(session: context.session, channel: channel, launch: launch)) }
        destinations.thread = { id, context in AnyView(ThreadScreenView(session: context.session, thread: id, fromParent: false, launch: launch, files: files)) }
        destinations.subthread = { id, context in AnyView(ThreadScreenView(session: context.session, thread: id, fromParent: true, launch: launch, files: files)) }
        destinations.newThread = { channel, context in
            AnyView(NewThreadView(session: context.session, channel: channel, choosing: launch.newThreadChoosing, sends: launch.newThreadSends) { id in
                // The page becomes the thread where it stands: no push, no pop, Back from it where Back from the new thread went.
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { shell.replace(.newThread(channel: channel), with: .thread(id)) }
            })
        }
        destinations.search = { channel, context in AnyView(SearchScreen(session: context.session, channel: channel, launch: launch)) }
        destinations.working = { context in AnyView(AcrossScreen(session: context.session, list: .working)) }
        destinations.unread = { context in AnyView(AcrossScreen(session: context.session, list: .unread)) }
        destinations.recent = { context in AnyView(RecentScreen(shell: shell, session: context.session)) }
        destinations.channels = { shell, context in AnyView(ChannelsSection(shell: shell, session: context.session)) }
        destinations.recents = { shell, context in AnyView(RecentWorkSection(shell: shell, session: context.session)) }
        destinations.artifacts = { thread, context in AnyView(ArtifactsScreenView(session: context.session, thread: thread)) }
        destinations.artifact = { id, context in AnyView(ArtifactPreviewView(session: context.session, artifact: id, confirmsShare: launch.artifactShare)) }
        return destinations
    }
}
