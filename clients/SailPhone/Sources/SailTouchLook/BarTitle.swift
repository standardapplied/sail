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
/// A `detail` is one quiet line under it (what the page is doing just now); it eases in and out and the title keeps its line.
public struct BarTitleItem: ToolbarContent {
    let title: String
    let detail: String?

    public init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    public var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            BarTitleStack(title: title, detail: detail)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

/// The title with its quiet line under it where it has one.
private struct BarTitleStack: View {
    let title: String
    let detail: String?
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            BarTitle(title)
            if let detail {
                Text(detail)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(1)
                    .transition(.opacity)
                    .accessibilityIdentifier("bar-detail")
            }
        }
        .animation(.linear(duration: Look.Timing.fade), value: detail)
    }
}

public extension View {
    /// The page's title, in the bar where the system puts it (inline, centred) but drawn as ``BarTitle``; the system keeps it as the
    /// page's navigation title, which VoiceOver and the Back button's long-press menu read. `detail` is a quiet line under it.
    func barTitle(_ title: String, detail: String? = nil) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { BarTitleItem(title, detail: detail) }
    }
}
