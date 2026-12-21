import SailAPI
import SailPanels
import SailPhoneSession
import SailTouchLook
import SwiftUI

/// The Inbox destination: what needs the person, in one place. Its rows are the shared ``InboxPanelModel``'s, fed from the phone's
/// session; the thread of a row is `threadScreen`'s, pushed over the list in a compact width and shown to its side in a regular one
/// (an iPad, a phone unfolded). The screen is the root of its place: the shell gives it the navigation bar and the menu button.
public struct InboxScreen<Thread: View>: View {
    @State private var held = HeldFeed()
    private let session: PhoneSession
    private let threadScreen: (InboxThread) -> Thread
    @Environment(\.look) private var look

    public init(session: PhoneSession, @ViewBuilder threadScreen: @escaping (InboxThread) -> Thread) {
        self.session = session
        self.threadScreen = threadScreen
    }

    /// The one feed this screen has: made the first time the body asks, never again.
    private var feed: InboxFeed {
        held.feed { InboxFeed(session: session, launch: InboxLaunch(arguments: CommandLine.arguments)) }
    }

    public var body: some View {
        Group {
            if feed.selection.placement == .split {
                HStack(spacing: 0) {
                    InboxList(feed: feed).containerRelativeFrame(.horizontal) { width, _ in CGFloat(PageSplit.listWidth(page: Double(width))) }
                    Rectangle().fill(Color(look.separator)).frame(width: Look.hairline).ignoresSafeArea()
                    detail
                }
            } else {
                InboxList(feed: feed)
                    .navigationDestination(item: Binding(get: { feed.selection.pushed }, set: { if $0 == nil { feed.close() } })) { thread in
                        threadScreen(thread).navigationBarTitleDisplayMode(.inline)
                    }
            }
        }
        .background(Color(look.surface).ignoresSafeArea())
        .onGeometryChange(for: InboxPlacement.self) { InboxPlacement(width: $0.size.width) } action: { feed.place($0) }
        .task { feed.start() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Look.Timing.ages))
                feed.tick()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let thread = feed.selection.detail {
            threadScreen(thread).id(thread)
        } else {
            VStack(spacing: Look.Space.s) {
                Text(InboxWords.chooseAnItem).sailTitle(.title).foregroundStyle(Color(look.text))
                Text(InboxWords.chooseBody).sailText(.body).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
            }
            .padding(Look.Space.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// What a thread's screen is until its builder's: its words as the Inbox opened it.
public struct InboxThreadPlaceholder: View {
    let thread: InboxThread
    @Environment(\.look) private var look

    public init(_ thread: InboxThread) {
        self.thread = thread
    }

    public var body: some View {
        VStack(spacing: Look.Space.s) {
            Text("Thread").sailTitle(.title).foregroundStyle(Color(look.text))
            Text(thread.thread).sailText(.small).foregroundStyle(Color(look.textSecondary))
        }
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
