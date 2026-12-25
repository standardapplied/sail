import SailDesign
import SailTouchLook
import SwiftUI

/// The quiet field at the top of Home: the magnifier and "Search" in the body's size and the tertiary ink on the well, as tall as the
/// app's other fields on the phone (a bar, 44) with a box's corners. It is a button: Search opens over Home with its field focused.
struct HomeSearchField: View {
    let open: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var height = Look.Size.bar

    var body: some View {
        Button(action: open) {
            HStack(spacing: Look.Space.s) {
                Image(systemName: Symbol.lens.rawValue).sailSymbol(.s, weight: .medium)
                Text(HomeWords.search).sailText(.body)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color(look.textTertiary))
            .padding(.horizontal, Look.Space.m)
            .frame(minHeight: height)
            .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
            .padding(.horizontal, Look.Space.l)
            .padding(.vertical, Look.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(HomeWords.search)
        .accessibilityAddTraits(.isSearchField)
        .accessibilityIdentifier("home-search")
    }
}

/// The line that stands in place of Needs you when nothing does: calm, in the secondary ink, a section's air above it.
struct HomeQuietLine: View {
    let words: String
    @Environment(\.look) private var look

    var body: some View {
        Text(words)
            .sailText(.body)
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.l)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
            .accessibilityIdentifier("home-nothing-needs-you")
    }
}

/// A section that could not be read: why, in the store's words, and Try again where it may help. One element, a button.
struct HomeFailedRow: View {
    let words: String
    let action: String?
    let retry: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: retry) {
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                Text(words).sailText(.small).foregroundStyle(Color(look.error)).lineLimit(2)
                if let action { Text(action).sailText(.small.weighted(.semibold)).foregroundStyle(Color(look.text)).fixedSize() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Look.Space.xl)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .accessibilityElement(children: .combine)
    }
}

/// The foot of a section that holds more than it shows: Show all and how many, in the secondary ink, where the titles stand.
struct HomeShowAllRow: View {
    let words: String
    let action: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.xs) {
                Text(words).sailText(.small.weighted(.medium))
                Image(systemName: Symbol.chevronTrailing.rawValue).sailSymbol(.xs, weight: .semibold)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color(look.textSecondary))
            .padding(.leading, Look.Space.xl + slot + Look.Space.m)
            .padding(.trailing, Look.Space.xl)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words)
        .accessibilityAddTraits(.isButton)
    }
}

/// A channel on Home: the channel's sign in the marks' slot, or the flare dot where something in it needs the person; its name, at
/// full weight while it holds something unread; and how many of its threads are at work. One line, a bar high, one element.
struct HomeChannelRow: View, Equatable {
    let line: HomeFacts.ChannelLine
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        HStack(spacing: Look.Space.m) {
            Group {
                if line.needsYou {
                    ThreadMarkView(mark: .needsYou)
                } else {
                    Text(ChannelRow.sign).sailText(.body).foregroundStyle(Color(look.textTertiary))
                }
            }
            .frame(width: slot, height: slot)
            Text(line.name)
                .sailText(line.unread || line.needsYou ? .body.weighted(.semibold) : .body)
                .foregroundStyle(Color(look.text))
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if line.working > 0 {
                HStack(spacing: Look.Space.xs) {
                    StatusGlyphView(glyph: .working).scaleEffect(0.8)
                    Text(HomeFacts.counted(line.working)).sailText(.micro).monospacedDigit()
                }
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize()
            }
        }
        .padding(.horizontal, Look.Space.xl)
        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.said)
    }

    nonisolated static func == (lhs: HomeChannelRow, rhs: HomeChannelRow) -> Bool {
        lhs.line == rhs.line
    }
}

/// A page-wide state of Home: its title in the serif heading, one line under it, and its one button where there is something to do.
struct HomeMessage: View {
    let title: String
    let words: String
    let action: String?
    let perform: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            Text(title).sailTitle(.heading).foregroundStyle(Color(look.text)).multilineTextAlignment(.center)
            Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
            if let action {
                Button(action: perform) {
                    Text(action)
                        .sailText(.labelStrong)
                        .foregroundStyle(Color(look.onInverse))
                        .padding(.horizontal, Look.Space.l)
                        .frame(minHeight: Look.Size.bar)
                        .background(Color(look.inverse), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Look.Space.xxl)
        .padding(.top, Look.Space.xxl * 4)
        .frame(maxWidth: .infinity)
    }
}

/// Skeleton rows in the shape of Home's: a head's short bar, then two-line rows (the mark's disc, the title's bar, the line's bar under
/// it, the time's at the end), nothing for ``Look/Timing/skeletonDelay`` so a fast read shows none, then fading in and pulsing, still
/// under Reduce Motion. VoiceOver hears it as one element.
struct HomeSkeleton: View {
    var rows = 3
    var sections = 2
    @State private var since: Date?
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        TimelineView(.animation(paused: since == nil || reduced)) { context in
            let elapsed = since.map { context.date.timeIntervalSince($0) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0 ..< sections, id: \.self) { section in
                    bar(width: 72, height: 10)
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.l + Look.Space.xs)
                        .padding(.bottom, Look.Space.s)
                    ForEach(0 ..< rows, id: \.self) { index in
                        row(index + section * rows)
                            .opacity(reduced ? 1 : elapsed.map { Loading.pulse(elapsed: $0, row: index) } ?? 1)
                    }
                }
            }
        }
        .opacity(since == nil ? 0 : 1)
        .animation(.linear(duration: Look.Timing.fade), value: since == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(HomeWords.loading)
        .task {
            try? await Task.sleep(for: .seconds(Look.Timing.skeletonDelay))
            if !Task.isCancelled { since = Date() }
        }
    }

    private func row(_ index: Int) -> some View {
        HStack(alignment: .top, spacing: Look.Space.m) {
            Circle().fill(Color(look.fillWellStrong)).frame(width: slot * 0.6, height: slot * 0.6).frame(width: slot, height: slot)
            VStack(alignment: .leading, spacing: Look.Space.s) {
                bar(width: [168, 132, 196, 148][index % 4], height: 12)
                bar(width: [220, 184, 240, 200][index % 4], height: 10)
            }
            .padding(.top, Look.Space.xs)
            Spacer(minLength: 0)
            bar(width: 32, height: 10).padding(.top, Look.Space.xs + 1)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, Look.Space.s)
        .frame(minHeight: Look.Size.rowTwoLine + Look.Space.s)
    }

    private func bar(width: Double, height: Double) -> some View {
        RoundedRectangle(cornerRadius: Look.Corner.mark).fill(Color(look.fillWellStrong)).frame(width: width, height: height)
    }
}
