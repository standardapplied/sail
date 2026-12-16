import SailLook
import SwiftUI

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
