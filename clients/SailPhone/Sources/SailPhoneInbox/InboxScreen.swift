import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// The Inbox destination: what needs the person, in one place. Its rows are the shared ``InboxPanelModel``'s, fed from the phone's
/// session. It is the list alone: the thread of a row is a page of the Inbox tab's path on the shell, which draws it beside the list
/// where the page is wide and over it where it is narrow, so the list only says which row is open and chooses another. The screen
/// is the root of its place: the shell gives it the navigation bar and the menu button.
public struct InboxScreen: View {
    @State private var held = HeldFeed()
    private let session: PhoneSession
    private let launch: InboxLaunch
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.listHasPageBeside) private var beside

    /// `launch` is what the one who composes the app asks the Inbox to open with: nothing, for the app itself.
    public init(session: PhoneSession, launch: InboxLaunch = InboxLaunch()) {
        self.session = session
        self.launch = launch
    }

    /// The one feed this screen has: made the first time the body asks, never again.
    private var feed: InboxFeed {
        held.feed { InboxFeed(session: session, launch: launch) }
    }

    private func wire(_ feed: InboxFeed) {
        feed.shows = { [shell] thread in
            if let thread { shell?.show(.thread(thread.thread), on: .inbox) } else { shell?.setPath([], of: .inbox) }
        }
    }

    public var body: some View {
        InboxList(feed: feed)
            .background(Color(look.surface).ignoresSafeArea())
            .onChange(of: beside, initial: true) { _, beside in feed.place(beside ? .split : .push) }
            .onChange(of: shell?.path(of: .inbox).first?.thread, initial: true) { _, open in feed.opened(thread: open) }
            .onChange(of: shell?.inboxOpenListAsked ?? 0, initial: true) { _, asked in feed.follow(openListAsked: asked) }
            .task {
                wire(feed)
                feed.start()
            }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Look.Timing.ages))
                    feed.tick()
                }
            }
    }
}

/// What stands beside the Inbox's list while no thread is open.
public struct InboxEmptyDetail: View {
    @Environment(\.look) private var look

    public init() {}

    public var body: some View {
        VStack(spacing: Look.Space.s) {
            Text(InboxWords.chooseAnItem).sailTitle(.title).foregroundStyle(Color(look.text))
            Text(InboxWords.chooseBody).sailText(.body).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.surface).ignoresSafeArea())
    }
}

/// Holds the screen's feed so it is made once. The screen's `init` runs on every pass of its parent's body and only the first value
/// of its `@State` is kept; a feed made there would be made and thrown away each time, so the feed is made here, when first read.
@MainActor
final class HeldFeed {
    private var held: InboxFeed?

    func feed(make: () -> InboxFeed) -> InboxFeed {
        if let held { return held }
        let made = make()
        held = made
        return made
    }
}
