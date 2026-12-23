import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// The channels as the design draws them: each channel with its threads nested beneath, and a thread's sub-threads one level further
/// in, folded by its count and chevron; in the regular width's side column the Channels head with its New thread pencil comes first
/// (Home has the pencil in its bar). It is drawn in a lazy stack and each line is its own small view, so hundreds of channels and
/// thousands of threads cost only the lines in sight; it redraws when the feed's panel does and when the place changes, and for no
/// other change of the store.
public struct ChannelsSection: View {
    let shell: PhoneShellModel
    let session: PhoneSession
    let headed: Bool
    @State private var feed: ChannelsFeed?
    @Environment(\.look) private var look

    public init(shell: PhoneShellModel, session: PhoneSession, headed: Bool = true) {
        self.shell = shell
        self.session = session
        self.headed = headed
    }

    public var body: some View {
        let destination = shell.homeSelection
        LazyVStack(alignment: .leading, spacing: 2) {
            if headed { head }
            if let feed {
                ForEach(DrawerRow.rows(of: feed.panel.lines, needing: feed.panel.needing, expanded: feed.panel.isExpanded, at: destination)) { row in
                    DrawerLine(row: row, panel: feed.panel).equatable()
                }
                .onChange(of: destination, initial: true) { _, place in feed.place(place) }
            }
        }
        .task(id: ObjectIdentifier(session)) { begin() }
    }

    /// The section's feed for this session: kept while the session is the same (the section comes back from under a page with its
    /// folds and its taps as they were), made anew for another.
    private func begin() {
        if let feed, feed.serves(session) { return feed.start() }
        feed?.stop()
        let made = ChannelsFeed(session: session, destination: shell.homeSelection) { [shell] in shell.select($0) }
        feed = made
        made.start()
    }

    private var head: some View {
        HStack(spacing: Look.Space.s) {
            Text("Channels")
                .sailText(.label)
                .foregroundStyle(Color(look.textSecondary))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { shell.select(.newThread(channel: nil)) } label: {
                Image(systemName: "square.and.pencil")
                    .sailSymbol(TouchIcon.row)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: Look.Size.bar, height: Look.Size.bar)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("New thread")
            .accessibilityIdentifier("side-new-thread")
        }
        .padding(.leading, Look.Space.m)
        .padding(.trailing, -Look.Space.xs)
        .padding(.top, Look.Space.s)
    }
}
