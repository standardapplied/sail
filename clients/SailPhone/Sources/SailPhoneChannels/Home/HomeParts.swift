import SailAPI
import SailDesign
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The measures of Home's parts: a tile's width and its gap to the next; a section head's height and its fold's target.
enum HomeMeasure {
    static let tileWidth = 112.0
    static let tileGap = Look.Space.s
    static let tileGlyphRow = 22.0
    static let headHeight = 52.0
    static let foldTarget = Look.Size.bar
    /// A mark in a one-line row's leading slot: an agent's square.
    static let rowMark = Look.Size.tileS
}

/// One of Home's tiles: its glyph (with the flare dot where it wants the person), its name and its count, in a box; a 44-point
/// target and more, one element, a button. Its count is a quiet bar while it is not known. It grows with the type, never clips.
struct HomeTileView: View {
    let tile: HomeFacts.Tile
    /// Its count in words; nil while it is not known.
    let count: String?
    let lit: Bool
    let open: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var width = HomeMeasure.tileWidth
    @ScaledMetric(relativeTo: .body) private var glyphRow = HomeMeasure.tileGlyphRow

    var body: some View {
        Button(action: open) { face }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(HomeWords.title(of: tile) + ", " + (count ?? HomeWords.loading))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("home-tile-" + tile.rawValue)
    }

    private var face: some View {
        let shape = RoundedRectangle(cornerRadius: Look.Corner.box)
        let ground = lit ? Color(look.fillWell) : Color(look.surface)
        return VStack(alignment: .leading, spacing: 0) {
            mark
            name
            counted
        }
        .padding(Look.Space.m)
        .frame(width: width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(ground, in: shape)
        .overlay { edge }
        .contentShape(shape)
    }

    /// The glyph, and the flare dot after it where the tile wants the person.
    private var mark: some View {
        let ink = lit ? Color(look.text) : Color(look.textSecondary)
        return HStack(spacing: Look.Space.xs + 2) {
            Image(systemName: Self.symbol(tile).rawValue).sailSymbol(.xl, weight: .medium).foregroundStyle(ink)
            if lit { Circle().fill(Color(look.accent)).frame(width: 8, height: 8) }
        }
        .frame(height: glyphRow)
    }

    private var name: some View {
        Text(HomeWords.title(of: tile))
            .sailText(lit ? .label.weighted(.semibold) : .label)
            .foregroundStyle(Color(look.text))
            .padding(.top, Look.Space.s)
    }

    /// Its count, or while it is not known a quiet bar where it will stand.
    @ViewBuilder
    private var counted: some View {
        if let count {
            Text(count).sailText(.small).foregroundStyle(Color(look.textSecondary)).monospacedDigit().lineLimit(2).fixedSize(horizontal: false, vertical: true)
        } else {
            let bar = RoundedRectangle(cornerRadius: Look.Corner.mark).fill(Color(look.fillWellStrong)).frame(width: 56, height: 10)
            Text(" ").sailText(.small).overlay(alignment: .leading) { bar }
        }
    }

    /// A hairline round a tile that is not lit; a lit one stands on its well alone.
    @ViewBuilder
    private var edge: some View {
        if !lit { RoundedRectangle(cornerRadius: Look.Corner.box).strokeBorder(Color(look.separator), lineWidth: Look.hairline) }
    }

    static func symbol(_ tile: HomeFacts.Tile) -> Symbol {
        switch tile {
        case .needsYou: .inbox
        case .working: .agent
        case .unread: .bubble
        case .recent: .clock
        }
    }
}

/// A section's head: its glyph and title, which open its whole page where it has one (a small chevron after the title says so),
/// and at its end the fold, a 44-point target whose chevron points up while the section is open and down while it is folded. A
/// section with no page of its own folds from its title too.
struct HomeSectionHead: View {
    let section: HomeFacts.Section
    let folded: Bool
    /// Opens the section's page; nil where it has none.
    let open: (() -> Void)?
    /// Makes a new one of what the section lists, from the plus before the fold; nil where it offers none.
    var add: (() -> Void)?
    let fold: () -> Void
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot
    @ScaledMetric(relativeTo: .body) private var height = HomeMeasure.headHeight

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open ?? fold) {
                HStack(spacing: Look.Space.m) {
                    Image(systemName: Self.symbol(section).rawValue)
                        .sailSymbol(.l, weight: .medium)
                        .foregroundStyle(Color(look.textSecondary))
                        .frame(width: slot)
                    HStack(spacing: Look.Space.xs) {
                        Text(HomeWords.title(of: section)).sailText(.labelStrong).foregroundStyle(Color(look.text))
                        if open != nil {
                            Image(systemName: Symbol.chevronTrailing.rawValue).sailSymbol(.xs, weight: .semibold).foregroundStyle(Color(look.textTertiary))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, Look.Space.xl)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(HomeWords.title(of: section))
            .accessibilityAddTraits(open == nil ? [.isHeader] : [.isHeader, .isButton])
            .accessibilityIdentifier("home-section-" + section.rawValue)
            if let add {
                Button(action: add) {
                    Image(systemName: Symbol.plus.rawValue)
                        .sailSymbol(.s, weight: .semibold)
                        .foregroundStyle(Color(look.textSecondary))
                        .frame(width: HomeMeasure.foldTarget, height: HomeMeasure.foldTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tip(HomeWords.add(section))
                .accessibilityLabel(HomeWords.add(section))
                .accessibilityIdentifier("home-add-" + section.rawValue)
            }
            Button(action: fold) {
                Image(systemName: Symbol.chevronDown.rawValue)
                    .sailSymbol(.s, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
                    .rotationEffect(.degrees(folded ? 0 : 180))
                    .animation(TouchMotion.step(reduced: reduced), value: folded)
                    .frame(width: HomeMeasure.foldTarget, height: HomeMeasure.foldTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip(HomeWords.fold(section, folded: folded))
            .padding(.trailing, Look.Space.s)
            .accessibilityLabel(HomeWords.fold(section, folded: folded))
            .accessibilityIdentifier("home-fold-" + section.rawValue)
        }
    }

    static func symbol(_ section: HomeFacts.Section) -> Symbol {
        switch section {
        case .channels: .hash
        case .agents: .agent
        case .artifacts: .document
        }
    }
}

/// A one-line row of a section: what leads it in the marks' slot, its name, and what stands at its end; a bar high, one element.
private struct HomeLine<Lead: View, Trail: View>: View {
    let name: String
    var strong = false
    let said: String
    @ViewBuilder let lead: Lead
    @ViewBuilder let trail: Trail
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        HStack(spacing: Look.Space.m) {
            lead.frame(width: slot, height: slot)
            Text(name)
                .sailText(strong ? .body.weighted(.semibold) : .body)
                .foregroundStyle(Color(look.text))
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            trail.fixedSize()
        }
        .padding(.horizontal, Look.Space.xl)
        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(said)
        .accessibilityAddTraits(.isButton)
    }
}

/// The flare dot at a row's end: something in it needs the person.
private struct NeedsDot: View {
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var side = 8.0

    var body: some View {
        Circle().fill(Color(look.accent)).frame(width: side, height: side)
    }
}

/// A channel on Home: the channel's sign in the marks' slot; its name, at full weight while it holds something unread or needs the
/// person; and at its end the flare dot where something in it needs them, or how many of its threads are at work.
struct HomeChannelRow: View, Equatable {
    let line: HomeFacts.ChannelLine
    @Environment(\.look) private var look

    var body: some View {
        HomeLine(name: line.name, strong: line.unread || line.needsYou, said: line.said) {
            Text(ChannelRow.sign).sailText(.body).foregroundStyle(Color(look.textTertiary))
        } trail: {
            if line.needsYou {
                NeedsDot()
            } else if line.working > 0 {
                Text(HomeFacts.counted(line.working) + " working").sailText(.small).foregroundStyle(Color(look.textTertiary)).monospacedDigit()
            }
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
    }
}

/// A company agent on Home: its mark, its name, and where it stands at its end.
struct HomeAgentRow: View, Equatable {
    let line: HomeFacts.AgentLine
    @Environment(\.look) private var look

    var body: some View {
        HomeLine(name: line.name, said: line.said) {
            AgentMark(letters: line.letters, side: HomeMeasure.rowMark)
        } trail: {
            switch line.stands {
            case .needsYou: NeedsDot()
            case .working:
                HStack(spacing: Look.Space.xs) {
                    StatusGlyphView(glyph: .working).scaleEffect(0.8)
                    Text(HomeWords.working).sailText(.small)
                }
                .foregroundStyle(Color(look.textSecondary))
            case let .quiet(words?): Text(words).sailText(.small).foregroundStyle(Color(look.textTertiary))
            case .quiet(nil): EmptyView()
            }
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
    }
}

/// An artifact on Home: its kind's glyph, its title, and its kind in words at its end.
struct HomeArtifactRow: View, Equatable {
    let line: HomeFacts.ArtifactLine
    @Environment(\.look) private var look

    var body: some View {
        HomeLine(name: line.title, said: line.title + ", " + line.kindName) {
            Image(systemName: ArtifactGlyph.symbol(line.kind).rawValue).sailSymbol(.m, weight: .medium).foregroundStyle(Color(look.textSecondary))
        } trail: {
            Text(line.kindName).sailText(.small).foregroundStyle(Color(look.textTertiary))
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
    }
}

/// The line that stands in a section that holds nothing: calm, in the secondary ink, where its rows' names stand.
struct HomeQuietLine: View {
    let words: String
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        Text(words)
            .sailText(.small)
            .foregroundStyle(Color(look.textSecondary))
            .padding(.leading, Look.Space.xl + slot + Look.Space.m)
            .padding(.trailing, Look.Space.xl)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
    }
}

/// A section that could not be read: why, in the store's words, and Try again where it may help. One element, a button.
struct HomeFailedRow: View {
    let words: String
    let action: String?
    let retry: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        Button(action: retry) {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if let action { Text(action).sailText(.small.weighted(.semibold)).foregroundStyle(Color(look.text)) }
            }
            .padding(.vertical, Look.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Look.Space.xl + slot + Look.Space.m)
            .padding(.trailing, Look.Space.xl)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .accessibilityElement(children: .combine)
    }
}

/// The foot of a section that holds more than it shows: Show all and how many, in the secondary ink, where the names stand.
struct HomeShowAllRow: View {
    let words: String
    let action: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.xs) {
                Text(words).sailText(.small.weighted(.medium))
                Image(systemName: Symbol.chevronDown.rawValue).sailSymbol(.xs, weight: .semibold)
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
        .accessibilityIdentifier("home-show-all-channels")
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

/// Skeleton one-line rows in a section's shape (a mark's square, a name's bar), nothing for ``Look/Timing/skeletonDelay`` so a fast
/// read shows none, then fading in and pulsing, still under Reduce Motion. VoiceOver hears them as one element.
struct HomeSkeletonRows: View {
    var rows = 3
    @State private var since: Date?
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        TimelineView(.animation(paused: since == nil || reduced)) { context in
            let elapsed = since.map { context.date.timeIntervalSince($0) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0 ..< rows, id: \.self) { index in
                    row(index).opacity(reduced ? 1 : elapsed.map { Loading.pulse(elapsed: $0, row: index) } ?? 1)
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
        HStack(spacing: Look.Space.m) {
            RoundedRectangle(cornerRadius: Look.Corner.mark).fill(Color(look.fillWellStrong)).frame(width: slot * 0.7, height: slot * 0.7).frame(width: slot)
            RoundedRectangle(cornerRadius: Look.Corner.mark).fill(Color(look.fillWellStrong)).frame(width: [132, 104, 156, 118][index % 4], height: 11)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Look.Space.xl)
        .frame(minHeight: Look.Size.bar)
    }
}
