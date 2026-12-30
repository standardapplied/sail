import SailLook
import SwiftUI

/// Content that scrolls where it is taller than its room; drawn offscreen, where no AppKit-backed scroller draws, a plain stack.
/// `lazy`: for a list that can be long (DESIGN-SYSTEM.md section 3.7, "snappiness"), its rows are made as they scroll into
/// view; they are then its content's own children (a `ForEach` of rows, not a stack of them), and a row out of view is not in
/// the window for VoiceOver, the keys or the drive to find until it is scrolled to. `fills`: its content is given at least the
/// room's height, so a part of it that takes what is left over (a form's text area) fills the room, and scrolls only once the
/// rest needs more.
public struct Scrolls<Content: View>: View {
    let lazy: Bool
    let fills: Bool
    let content: Content
    @Environment(\.drawsOffscreen) private var offscreen

    public init(lazy: Bool = false, fills: Bool = false, @ViewBuilder content: () -> Content) {
        self.lazy = lazy
        self.fills = fills
        self.content = content()
    }

    public var body: some View {
        if offscreen {
            VStack(spacing: 0) { content }.frame(maxHeight: .infinity, alignment: .top)
        } else if fills {
            GeometryReader { room in
                ScrollView { VStack(spacing: 0) { content }.frame(minHeight: room.size.height, alignment: .top) }.scrollIndicators(.automatic)
            }
        } else if lazy {
            ScrollView { LazyVStack(spacing: 0) { content } }.scrollIndicators(.automatic)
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
    /// A list's rows walked by the keys (DESIGN-SYSTEM.md section 6a, principle 3): holding them, ↑ and ↓ choose the row before or
    /// after `chosen` among `ids`, the first or the last where none is chosen, and stop at its ends; Home and End the first and the
    /// last; typing chooses the next row whose title in `titles` starts with what was typed; Escape gives the keys back to the main
    /// surface (`leave`). While `editing` (a row renamed in place) only the arrows are the list's: Home, End, letters and Escape
    /// are the field's. Each new `asked` gives the list the keys. The one way a SwiftUI list takes these keys, and is given them.
    func listKeys(
        _ ids: [String], chosen: String?, asked: Int = 0, titles: [String: String] = [:], leave: (@MainActor () -> Void)? = nil, editing: Bool = false,
        choose: @escaping @MainActor (String) -> Void
    ) -> some View {
        modifier(ListKeys(ids: ids, chosen: chosen, asked: asked, titles: editing ? [:] : titles, leave: editing ? nil : leave, editing: editing, choose: choose))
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
    let titles: [String: String]
    let leave: (@MainActor () -> Void)?
    let editing: Bool
    let choose: @MainActor (String) -> Void
    @FocusState private var focused: Bool
    @State private var typed = TypeAhead()

    package func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onChange(of: asked) { focused = true }
            .onKeyPress(.upArrow) { step(-1) }
            .onKeyPress(.downArrow) { step(1) }
            .onKeyPress(.home) { editing ? .ignored : pick(ids.first) }
            .onKeyPress(.end) { editing ? .ignored : pick(ids.last) }
            .onKeyPress(.escape) {
                guard let leave else { return .ignored }
                leave()
                return .handled
            }
            .onKeyPress(characters: .alphanumerics, phases: .down) { press in
                guard !titles.isEmpty, press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
                return pick(typed.next(press.characters, after: chosen, in: ids, titles: titles, at: .now))
            }
    }

    private func pick(_ id: String?) -> KeyPress.Result {
        guard let id else { return .ignored }
        choose(id)
        return .handled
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

/// Typing in a list, as macOS lists take it: what was typed within a second of the key before it, and the row it chooses: the
/// first, from the one chosen on, whose title starts with it, case and accents aside.
package struct TypeAhead: Equatable {
    package static let pause = 1.0
    package private(set) var typed = ""
    private var last = Date.distantPast

    package init() {}

    package mutating func next(_ characters: String, after chosen: String?, in ids: [String], titles: [String: String], at now: Date) -> String? {
        typed = now.timeIntervalSince(last) > Self.pause ? characters : typed + characters
        last = now
        let start = chosen.flatMap(ids.firstIndex(of:)) ?? 0
        let order = Array(ids[start...] + ids[..<start])
        return order.first { titles[$0]?.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

public extension View {
    /// `chord` of the shortcut registry pressed while this holds the keys: `perform` says whether it took it (DESIGN-SYSTEM.md
    /// section 6a: a handler reads its key from the registry).
    func onKey(_ chord: KeyChord, perform: @escaping @MainActor () -> Bool) -> some View {
        let key = Character(chord.listKey)
        return onKeyPress(keys: [KeyEquivalent(key), KeyEquivalent(Character(String(key).uppercased()))], phases: .down) { press in
            guard press.modifiers.intersection([.command, .option, .control, .shift]) == chord.eventModifiers else { return .ignored }
            return perform() ? .handled : .ignored
        }
    }
}

extension KeyChord {
    /// Its modifiers as SwiftUI's key press says them.
    var eventModifiers: EventModifiers {
        var modifiers: EventModifiers = []
        if command { modifiers.insert(.command) }
        if option { modifiers.insert(.option) }
        if shift { modifiers.insert(.shift) }
        if control { modifiers.insert(.control) }
        return modifiers
    }
}
