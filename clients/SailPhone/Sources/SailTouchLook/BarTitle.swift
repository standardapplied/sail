import SailDesign
import SwiftUI

/// A page's title as the bar draws it: one line in the label's strong style, cut at its end, in the page's ink. A thread's head draws
/// its first line with it, and every page with a title of one line in its bar with ``SwiftUI/View/barTitle(_:)``, so no bar sets
/// a title in the system's own face and size beside one set in the design's.
public struct BarTitle: View {
    let title: String
    @Environment(\.look) private var look

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .sailText(.labelStrong)
            .foregroundStyle(Color(look.text))
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

/// ``BarTitle`` where the system puts a page's title: the bar's centre, with no glass under it, said to VoiceOver as the page's header.
public struct BarTitleItem: ToolbarContent {
    let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            BarTitle(title)
                .accessibilityAddTraits(.isHeader)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

public extension View {
    /// The page's title, in the bar where the system puts it (inline, centred) but drawn as ``BarTitle``; the system keeps it as the
    /// page's navigation title, which VoiceOver and the Back button's long-press menu read.
    func barTitle(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { BarTitleItem(title) }
    }
}
