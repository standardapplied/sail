import SailLook
import SwiftUI

/// What is pressed or chosen in a SwiftUI view, one recipe (DESIGN.md, "Neutral fills"): nothing at rest, `fillHover` under the
/// pointer, `fillChosen` where you are, `fillPressed` while pressed, on a tile at the control's corner; dimmed while off. A row,
/// an icon button and a rail's destination are each this tile round their own content.
public struct TileStyle: ButtonStyle {
    let chosen: Bool

    public init(chosen: Bool = false) {
        self.chosen = chosen
    }

    public func makeBody(configuration: Configuration) -> some View {
        Tiled(label: configuration.label, chosen: chosen, pressed: configuration.isPressed)
    }

    private struct Tiled<Label: View>: View {
        let label: Label
        let chosen: Bool
        let pressed: Bool
        @Environment(\.look) private var look
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            label
                .background(RoundedRectangle(cornerRadius: Look.Corner.control).fill(fill))
                .contentShape(RoundedRectangle(cornerRadius: Look.Corner.control))
                .opacity(enabled ? 1 : Look.dim)
                .onHover { hovering = $0 }
        }

        private var fill: Color {
            if pressed, enabled { return Color(look.fillPressed) }
            if chosen { return Color(look.fillChosen) }
            return hovering && enabled ? Color(look.fillHover) : .clear
        }
    }
}

/// An action offered as an icon alone (DESIGN.md, "Which to use where"): the icon in the secondary ink on a quiet tile `side`
/// square, named by its tooltip, with its menu key after its name where it has one, and to VoiceOver; where it is off, its reason
/// is its tooltip.
public struct IconButton: View {
    let icon: LineIcon
    let label: String
    let key: String?
    let side: Double
    let why: String?
    let action: () -> Void
    @Environment(\.look) private var look

    public init(_ icon: LineIcon, label: String, key: String? = nil, side: Double = Look.Size.controlSmall, why: String? = nil, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.key = key
        self.side = side
        self.why = why
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            LineIconView(icon, side: ButtonSize.mark)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: side, height: side)
        }
        .buttonStyle(TileStyle())
        .disabled(why != nil)
        .tip(why ?? label, key: why == nil ? key : nil)
        .accessibilityLabel(label)
        .accessibilityHint(why ?? "")
    }
}

public extension View {
    /// What the view is, said on hover by the app's tooltip, the one card every view's ``AppKit/NSView/tip`` shows (DESIGN.md,
    /// "Which to use where"), `key` after the words in mono and the card `beside` the view rather than under it (a rail item's); nil
    /// says nothing. SwiftUI's own `.help` is never used: it is the system's tooltip, which the design does not draw. Drawn
    /// offscreen, where no AppKit view stands, it is nothing.
    func tip(_ words: String?, key: String? = nil, beside: Bool = false) -> some View {
        modifier(Tipped(words: words, key: key, beside: beside))
    }
}

/// A view and its tooltip's anchor behind it, told by SwiftUI's hover whether the pointer is over the view.
private struct Tipped: ViewModifier {
    let words: String?
    let key: String?
    let beside: Bool
    @State private var over = false
    @Environment(\.drawsOffscreen) private var offscreen

    func body(content: Content) -> some View {
        if offscreen {
            content
        } else {
            content
                .background(Anchor(words: words, key: key, beside: beside, over: over))
                .onHover { over = $0 }
        }
    }

    private struct Anchor: NSViewRepresentable {
        let words: String?
        let key: String?
        let beside: Bool
        let over: Bool

        func makeNSView(context _: Context) -> TipAnchor {
            TipAnchor()
        }

        func updateNSView(_ anchor: TipAnchor, context _: Context) {
            anchor.tell(words, key: key, beside: beside, over: over)
        }
    }
}

/// Content that scrolls where it is taller than its room; drawn offscreen, where no AppKit-backed scroller draws, a plain stack.
public struct Scrolls<Content: View>: View {
    let content: Content
    @Environment(\.drawsOffscreen) private var offscreen

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        if offscreen {
            VStack(spacing: 0) { content }.frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView { VStack(spacing: 0) { content } }.scrollIndicators(.automatic)
        }
    }
}

/// The one divider's line (DESIGN.md, "Which to use where"): 1 pt of `separator`, across or down.
public struct Hairline: View {
    public enum Axis {
        case across, down
    }

    let axis: Axis
    @Environment(\.look) private var look

    public init(_ axis: Axis) {
        self.axis = axis
    }

    public var body: some View {
        Rectangle()
            .fill(Color(look.separator))
            .frame(width: axis == .down ? Look.hairline : nil, height: axis == .across ? Look.hairline : nil)
            .accessibilityHidden(true)
    }
}

/// A name typed over where it stands (DESIGN.md, "Which to use where": rename something in place): the row's field in its row, the
/// name's own style, on the field's ground with the focus's 1 pt edge, taking the keys as it shows. Return keeps what is typed, as
/// the keys going elsewhere do; Escape keeps the name. It ends once.
public struct RenameField: View {
    let end: (String?) -> Void
    @State private var text: String
    @State private var ended = false
    @FocusState private var focused: Bool
    @Environment(\.look) private var look

    public init(_ name: String, end: @escaping (String?) -> Void) {
        self.end = end
        _text = State(initialValue: name)
    }

    public var body: some View {
        let paint = FieldPaint(.row, FieldState(editing: true), look: look)
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(.interface(.label))
            .foregroundStyle(Color(look.text))
            .padding(.horizontal, FieldSize.row.inset)
            .frame(height: FieldSize.row.height)
            .background(RoundedRectangle(cornerRadius: Look.Corner.control).fill(Color(paint.fill)))
            .overlay(RoundedRectangle(cornerRadius: Look.Corner.control).strokeBorder(Color(paint.edge), lineWidth: Look.hairline))
            .focused($focused)
            .task { focused = true }
            .onSubmit { finish(text) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { _, holds in
                if !holds { finish(text) }
            }
    }

    private func finish(_ typed: String?) {
        guard !ended else { return }
        ended = true
        end(typed)
    }
}

public extension View {
    /// A list's rows walked by the keys: holding them, ↑ and ↓ choose the row before or after `chosen` among `ids`, the first or
    /// the last where none is chosen, and stop at its ends; each new `asked` gives the list the keys. The one way a SwiftUI list
    /// takes the arrow keys, and is given them.
    func listKeys(_ ids: [String], chosen: String?, asked: Int = 0, choose: @escaping @MainActor (String) -> Void) -> some View {
        modifier(ListKeys(ids: ids, chosen: chosen, asked: asked, choose: choose))
    }

    /// A tree's rows folded by the keys: → opens the row the keys stand on (`fold(true)`), ← closes it (`fold(false)`), mirrored
    /// right to left.
    func foldKeys(_ fold: @escaping @MainActor (Bool) -> Void) -> some View {
        modifier(FoldKeys(fold: fold))
    }
}

package struct FoldKeys: ViewModifier {
    let fold: @MainActor (Bool) -> Void
    @Environment(\.layoutDirection) private var direction

    package func body(content: Content) -> some View {
        content
            .onKeyPress(.rightArrow) { folded(direction == .leftToRight) }
            .onKeyPress(.leftArrow) { folded(direction == .rightToLeft) }
    }

    private func folded(_ open: Bool) -> KeyPress.Result {
        fold(open)
        return .handled
    }
}

package struct ListKeys: ViewModifier {
    let ids: [String]
    let chosen: String?
    let asked: Int
    let choose: @MainActor (String) -> Void
    @FocusState private var focused: Bool

    package func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onChange(of: asked) { focused = true }
            .onKeyPress(.upArrow) { step(-1) }
            .onKeyPress(.downArrow) { step(1) }
    }

    private func step(_ by: Int) -> KeyPress.Result {
        guard let next = Self.next(after: chosen, by: by, in: ids) else { return .ignored }
        choose(next)
        return .handled
    }

    /// The id `by` rows from `chosen` among `ids`, held at the ends; the first or the last where none is chosen.
    package static func next(after chosen: String?, by: Int, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let at = chosen.flatMap(ids.firstIndex(of:)) else { return by > 0 ? ids.first : ids.last }
        return ids[min(max(at + by, 0), ids.count - 1)]
    }
}

/// The app's one segmented control (``Segments``) in a SwiftUI view, a small button's height and the width it is given: its choices,
/// the one chosen, each named to VoiceOver and the drive by `id`, in the look in force; a choice made by a click or a press tells
/// `choose`.
package struct SegmentsView<Choice: Equatable>: NSViewRepresentable {
    let choices: [Choice]
    let chosen: Choice
    let voice: String
    let said: (Choice) -> String
    let id: (Choice) -> String
    let choose: @MainActor (Choice) -> Void
    @Environment(\.look) private var look

    package init(
        _ choices: [Choice], chosen: Choice, voice: String, said: @escaping (Choice) -> String, id: @escaping (Choice) -> String,
        choose: @escaping @MainActor (Choice) -> Void
    ) {
        self.choices = choices
        self.chosen = chosen
        self.voice = voice
        self.said = said
        self.id = id
        self.choose = choose
    }

    package func makeNSView(context _: Context) -> Segments<Choice> {
        let segments = Segments(choices, chosen: chosen, height: ButtonSize.small.height, voice: voice, look: look, said: said)
        for (button, choice) in zip(segments.buttons, choices) {
            button.setAccessibilityIdentifier(id(choice))
        }
        return segments
    }

    package func updateNSView(_ segments: Segments<Choice>, context _: Context) {
        segments.look = look
        segments.chosen = chosen
        segments.onChoose = choose
    }

    package func sizeThatFits(_ proposal: ProposedViewSize, nsView segments: Segments<Choice>, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? segments.fittingSize.width, height: ButtonSize.small.height)
    }
}
