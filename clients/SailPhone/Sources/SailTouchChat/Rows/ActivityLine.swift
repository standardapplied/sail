import SailDesign
import SailTouchLook
import SwiftUI

/// The one quiet line over a thread's composer that says what is happening in it: "Claude Code is working · Codex is next", "Claude
/// Code · Running the test suite", "Codex is next", "2 sub-threads working", "Idle · next check at 14:00" on a routine's desk, or,
/// in a sub-thread, "Steered from Ship terminal header". Its words are a lead, a name the
/// line stresses and a trail, so the name can be drawn in the strong ink; ``said`` is all of them, what VoiceOver reads.
public struct ActivityLine: Equatable, Sendable {
    /// The glyph it leads with: an agent's turn open, an agent waiting to run, the sub-thread's start at rest, or a routine's desk
    /// at rest between its runs.
    public enum Mark: Equatable, Sendable {
        case working, waiting, steered, idle
    }

    public let mark: Mark
    public let lead: String
    public let strong: String
    public let trail: String
    /// The stressed name is the thread a sub-thread was started from, and a press on it goes there.
    public let steered: Bool
    /// A press opens what is happening in the thread (its sheet): the whole line on a thread of its channel's own, the chevron at
    /// its end in a sub-thread, where the words go to the parent.
    public let opens: Bool

    public init(mark: Mark, lead: String = "", strong: String = "", trail: String = "", steered: Bool = false, opens: Bool = true) {
        self.mark = mark
        self.lead = lead
        self.strong = strong
        self.trail = trail
        self.steered = steered
        self.opens = opens
    }

    /// Every word of it, untruncated.
    public var said: String {
        lead + strong + trail
    }
}

/// The words the activity line and its sheet say to VoiceOver and on their controls, each once.
public enum ActivityWords {
    public static let hint = "Shows what is happening in this thread"
    public static let parentHint = "Opens the thread it was started from"
    public static let open = "In this thread"
}

/// The line over the composer (``ActivityLine``): one line always, its tail cut, 13 pt in the secondary ink with the stressed name in
/// the strong one, the working mark at its start and a chevron at its end; a 44 pt target that opens the thread's sheet, or, in a
/// sub-thread, goes to the thread it was started from, with the chevron alone opening the sheet.
public struct ActivityLineView: View {
    private let line: ActivityLine
    private let open: () -> Void
    private let parent: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var size = TextStyle<TextFace.Sans>.small.size * TouchScale.growth

    public init(_ line: ActivityLine, open: @escaping () -> Void, parent: @escaping () -> Void = {}) {
        self.line = line
        self.open = open
        self.parent = parent
    }

    public var body: some View {
        if line.steered {
            HStack(spacing: 0) {
                Button(action: parent) { words.frame(maxWidth: .infinity, alignment: .leading) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(line.said)
                    .accessibilityHint(ActivityWords.parentHint)
                    .accessibilityIdentifier("thread-activity-parent")
                if line.opens {
                    Button(action: open) { chevron.frame(width: Look.Size.bar, height: Look.Size.bar).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .tip(ActivityWords.open)
                        .accessibilityHint(ActivityWords.hint)
                        .accessibilityIdentifier("thread-activity")
                }
            }
        } else {
            Button(action: open) {
                HStack(spacing: Look.Space.s) {
                    words
                    chevron
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.said)
            .accessibilityHint(ActivityWords.hint)
            .accessibilityIdentifier("thread-activity")
        }
    }

    private var words: some View {
        HStack(spacing: Look.Space.s) {
            mark
            Text(attributed)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, Look.Space.s)
        .frame(minHeight: Look.Size.bar)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var mark: some View {
        switch line.mark {
        case .working: StatusGlyphView(glyph: .working)
        case .waiting: StatusGlyphView(glyph: .waiting)
        case .idle: StatusGlyphView(glyph: .ready)
        case .steered:
            Image(systemName: "arrow.triangle.branch")
                .sailSymbol(.s, weight: .medium)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: StatusGlyph.side, height: StatusGlyph.side)
                .accessibilityHidden(true)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.down")
            .sailSymbol(.xs, weight: .semibold)
            .foregroundStyle(Color(look.textTertiary))
            .padding(.trailing, Look.Space.s)
            .accessibilityHidden(true)
    }

    private var attributed: AttributedString {
        var lead = AttributedString(line.lead), strong = AttributedString(line.strong), trail = AttributedString(line.trail)
        let plain = Font(TouchFont.sans(.small, size: size)), heavy = Font(TouchFont.sans(.small.weighted(.semibold), size: size))
        lead.font = plain
        trail.font = plain
        lead.foregroundColor = Color(look.textSecondary)
        trail.foregroundColor = Color(look.textSecondary)
        strong.font = heavy
        strong.foregroundColor = Color(look.text)
        return lead + strong + trail
    }
}
