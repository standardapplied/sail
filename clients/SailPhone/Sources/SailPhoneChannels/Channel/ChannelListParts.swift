import SailDesign
import SailTouchLook
import SwiftUI

/// A group's head on a channel's page and on Home: its name in the small style at full weight and, where it counts, how many threads
/// it holds, in quiet ink, a section's air above it. A header to VoiceOver.
struct ChannelGroupHead: View, Equatable {
    let title: String
    let count: String?
    @Environment(\.look) private var look

    init(title: String, count: String?) {
        self.title = title
        self.count = count
    }

    init(group: ChannelLayout.Group, count: Int?) {
        self.init(title: group.title, count: count.map(String.init))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
            Text(title).sailText(ThreadRowMeasure.headStyle)
            if let count { Text(count).sailText(.small.weighted(.medium)).monospacedDigit() }
        }
        .foregroundStyle(Color(look.textSecondary))
        .padding(.horizontal, ThreadRowMeasure.inset)
        .padding(.top, ThreadRowMeasure.headTop)
        .padding(.bottom, ThreadRowMeasure.headBottom)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(.isHeader)
    }

    nonisolated static func == (lhs: ChannelGroupHead, rhs: ChannelGroupHead) -> Bool {
        lhs.title == rhs.title && lhs.count == rhs.count
    }
}

/// The fold at the foot of Recent: a chevron in the marks' slot that turns down while it is open, Earlier, and how many threads it
/// holds where the page knows (every page read); never a guess. One element, a button, that says whether it is open.
struct EarlierRow: View, Equatable {
    let count: Int?
    let open: Bool
    let toggle: () -> Void
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Look.Space.m) {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(.s, weight: .medium)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: Look.Timing.chevron), value: open)
                    .frame(width: slot)
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                    Text("Earlier").sailText(.body)
                    if let words { Text(words).sailText(.micro) }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, Look.Space.xl)
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(["Earlier", words].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue(open ? "Shown" : "Folded")
        .accessibilityHint(open ? "Folds the older threads" : "Shows the older threads")
        .accessibilityIdentifier("channel-earlier")
    }

    private var words: String? {
        count.map { $0 == 1 ? "1 thread" : "\($0) threads" }
    }

    nonisolated static func == (lhs: EarlierRow, rhs: EarlierRow) -> Bool {
        lhs.count == rhs.count && lhs.open == rhs.open
    }
}
