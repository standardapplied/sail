import SailLook
import SwiftUI

/// A page of the main surface drawn in SwiftUI (Configure's, and every page after it), one scaffold: its head (``PageHead``), a
/// hairline, then its sections in a column no wider than ``widest``, which scrolls. Each part takes the design's tokens and nothing
/// of its own, so a new page is its words and its rows.
public enum PageMeasure {
    /// The widest a page's column stands, the Account's too.
    public static let widest = 720.0
}

/// A main surface's head: its title in the strong label, a header bar's height, the hairline under it the page's.
public struct PageHead: View {
    let title: String
    @Environment(\.look) private var look

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .font(.interface(.labelStrong))
            .foregroundStyle(Color(look.text))
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Look.Space.l)
            .frame(maxWidth: .infinity, minHeight: Look.Size.bar, maxHeight: Look.Size.bar, alignment: .leading)
    }
}

/// A page: its head, a hairline, and its sections, `Look.Space.xxl` apart in a column at most ``PageMeasure/widest`` wide, centred,
/// scrolling where they are taller than the room, on the main surface's ground.
public struct PageFrame<Content: View>: View {
    let title: String
    let content: Content
    @Environment(\.look) private var look

    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHead(title)
            Hairline(.across)
            Scrolls {
                VStack(alignment: .leading, spacing: Look.Space.xxl) { content }
                    .frame(maxWidth: PageMeasure.widest, alignment: .topLeading)
                    .padding(Look.Space.xxl)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(look.surface))
    }
}

/// A group's head (DESIGN.md, "Which to use where": label a section): its words in the eyebrow style, in the tertiary ink.
public struct Eyebrow: View {
    let words: String
    @Environment(\.look) private var look
    @Environment(\.mono) private var mono

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        Text(words)
            .font(mono.eyebrow)
            .kerning(mono.eyebrowKern)
            .textCase(.uppercase)
            .foregroundStyle(Color(look.textTertiary))
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section of a page: its eyebrow, then its rows in a list frame (a box's corner and a hairline, its rows cut to the corner inside
/// the hairline), and a quiet note under it where it has one.
public struct PageSection<Content: View>: View {
    let title: String
    let note: String?
    let content: Content
    @Environment(\.look) private var look

    public init(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Eyebrow(title)
            VStack(spacing: 0) { content }
                .clipShape(RoundedRectangle(cornerRadius: Look.Corner.box - Look.hairline))
                .padding(Look.hairline)
                .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).strokeBorder(Color(look.separator), lineWidth: Look.hairline))
            if let note {
                Text(note)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A row of a page's section, the main list's (``RowStyle/list``): what it names over its detail, and at its end what it offers.
/// A form's row is one too, its value the title and its control at its end; ``PageRowFrame`` holds a row whose title is a control.
public struct PageRow<Trailing: View>: View {
    let title: String
    let detail: String?
    let failed: String?
    let trailing: Trailing
    @Environment(\.look) private var look

    public init(_ title: String, detail: String? = nil, failed: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.failed = failed
        self.trailing = trailing()
    }

    public var body: some View {
        PageRowFrame(failed: failed) {
            Text(title)
                .font(.interface(.label))
                .foregroundStyle(Color(look.text))
            if let detail {
                Text(detail)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textSecondary))
            }
        } trailing: {
            trailing
        }
    }
}

public extension PageRow where Trailing == EmptyView {
    init(_ title: String, detail: String? = nil, failed: String? = nil) {
        self.init(title, detail: detail, failed: failed) { EmptyView() }
    }
}

/// A row's frame: its words, cut at their end on one line each, and what it offers at its end, the list row's sides and least
/// height; under them, in the error's ink, why the last thing asked of it was refused.
public struct PageRowFrame<Words: View, Trailing: View>: View {
    let failed: String?
    let words: Words
    let trailing: Trailing
    @Environment(\.look) private var look

    public init(failed: String? = nil, @ViewBuilder words: () -> Words, @ViewBuilder trailing: () -> Trailing) {
        self.failed = failed
        self.words = words()
        self.trailing = trailing()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.m) {
                VStack(alignment: .leading, spacing: 0) { words }
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                trailing
            }
            .frame(minHeight: RowStyle.list.height)
            if let failed {
                Text(failed)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.error))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, Look.Space.m)
            }
        }
        .padding(.leading, RowStyle.list.leading)
        .padding(.trailing, RowStyle.list.trailing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// A row as a list of a page draws it: what it names, its detail under it, and a quiet word at its end (a state: Off, Offline).
public struct PageRowFacts: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String?
    public let note: String?

    public init(id: String, title: String, detail: String? = nil, note: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.note = note
    }

    /// What VoiceOver hears of its row.
    public var said: String {
        [title, detail, note].compactMap(\.self).joined(separator: ", ")
    }
}

/// A section's rows, a hairline between each two, each named to the drive by `id`; pressed, each goes where `press` takes it.
public struct PageList: View {
    let rows: [PageRowFacts]
    let id: (String) -> String
    let press: ((String) -> Void)?
    @Environment(\.look) private var look

    public init(_ rows: [PageRowFacts], id: @escaping (String) -> String, press: ((String) -> Void)? = nil) {
        self.rows = rows
        self.id = id
        self.press = press
    }

    public var body: some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            if index > 0 { Hairline(.across) }
            Group {
                if let press {
                    Button { press(row.id) } label: { line(row).contentShape(Rectangle()) }
                        .buttonStyle(TileStyle())
                } else {
                    line(row)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.said)
            .accessibilityAddTraits(press == nil ? [] : .isButton)
            .accessibilityIdentifier(id(row.id))
        }
    }

    private func line(_ row: PageRowFacts) -> some View {
        PageRow(row.title, detail: row.detail) {
            if let note = row.note {
                Text(note)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textTertiary))
                    .lineLimit(1)
            }
        }
    }
}

/// What a page says in place of its rows (DESIGN.md, "Which to use where": say there is nothing here): its icon, a title, a body,
/// and what mends it where something does; the icon and the title in the error's ink where a read failed.
public struct PageNotice: View {
    let icon: LineIcon
    let title: String
    let words: String?
    let failed: Bool
    let action: String?
    let press: (() -> Void)?
    @Environment(\.look) private var look

    public init(_ icon: LineIcon, title: String, words: String? = nil, failed: Bool = false, action: String? = nil, press: (() -> Void)? = nil) {
        self.icon = icon
        self.title = title
        self.words = words
        self.failed = failed
        self.action = action
        self.press = press
    }

    public var body: some View {
        VStack(spacing: Look.Space.s) {
            LineIconView(icon, side: EmptyState.iconSide)
                .foregroundStyle(failed ? Color(look.error) : Color(look.textTertiary))
            Text(title)
                .font(.interface(.labelStrong))
                .foregroundStyle(failed ? Color(look.error) : Color(look.text))
            if let words {
                Text(words)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textSecondary))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action, let press {
                Button(action, action: press).buttonStyle(SailButtonStyle(.secondary))
            }
        }
        .frame(maxWidth: EmptyState.column)
        .frame(maxWidth: .infinity)
        .padding(.vertical, Look.Space.x3l)
        .accessibilityElement(children: .contain)
    }
}

/// The one button (DESIGN.md, "Which to use where") as SwiftUI draws it: `kind`'s paint in each state (``ButtonPaint``), `size`'s
/// height, padding and label, at a control's corner; dimmed while off.
public struct SailButtonStyle: ButtonStyle {
    let kind: ButtonKind
    let size: ButtonSize

    public init(_ kind: ButtonKind, size: ButtonSize = .small) {
        self.kind = kind
        self.size = size
    }

    public func makeBody(configuration: Configuration) -> some View {
        Painted(label: configuration.label, kind: kind, size: size, pressed: configuration.isPressed)
    }

    private struct Painted<Label: View>: View {
        let label: Label
        let kind: ButtonKind
        let size: ButtonSize
        let pressed: Bool
        @Environment(\.look) private var look
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let paint = ButtonPaint(kind, ButtonState(enabled: enabled, hovered: hovering, pressed: pressed), look: look)
            label
                .font(.interface(paint.strong ? size.label.weighted(.semibold) : size.label))
                .foregroundStyle(Color(paint.label))
                .lineLimit(1)
                .padding(.horizontal, size.padding)
                .frame(height: size.height)
                .background(RoundedRectangle(cornerRadius: size.radius).fill(paint.fill.map { Color($0) } ?? .clear))
                .overlay(RoundedRectangle(cornerRadius: size.radius).strokeBorder(paint.edge.map { Color($0) } ?? .clear, lineWidth: Look.hairline))
                .contentShape(RoundedRectangle(cornerRadius: size.radius))
                .opacity(paint.opacity)
                .onHover { hovering = $0 }
        }
    }
}
