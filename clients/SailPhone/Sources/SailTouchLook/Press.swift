import SailDesign
import SwiftUI

/// The phone's presses (DESIGN-SYSTEM.md section 3.7, Press): every press answers as the finger lands, at once, with a fill or a
/// dim, and lets go over `fast`; nothing scales. Every button takes one of the kit's styles, by what it is, and the system's
/// `.plain` and `.borderless` are not used in a screen, which give no answer of ours:
///
/// - `.row`, `.row(_:rest:id:)` (``RowPress``): a list's row, the fill under the whole row.
/// - `.card(_:look:outlined:page:)` (``CardButtonStyle``): a card's or a sheet's button, filled or outlined, by its kind.
/// - `.dim` (``DimPress``): what is drawn by its label alone: an icon in a bar or a row, a link's words, a fold's head, a tab, a
///   capsule or a card that is one target.
/// - `.disc`, `.disc(side:ready:)` (``InkDiscPress``): the ink disc, a primary as a circle: the composer's Send and Stop, New thread.
/// - `.tile`, `.tile(lit:)` (``TouchTilePress``): a tile.
///
/// A button at a row's end takes ``RowButtonStyle``.
public extension ButtonStyle where Self == DimPress {
    /// What is drawn by its label alone, dimmed while a finger is on it.
    static var dim: DimPress {
        DimPress()
    }
}

public extension ButtonStyle where Self == InkDiscPress {
    /// The ink disc, as large as its label.
    static var disc: InkDiscPress {
        InkDiscPress()
    }

    /// The ink disc `side` across at the middle of a larger target; on the quiet well, and pressed the same, while not `ready`.
    static func disc(side: Double, ready: Bool = true) -> InkDiscPress {
        InkDiscPress(side: side, ready: ready)
    }
}

public extension ButtonStyle where Self == TouchTilePress {
    /// A tile's ground and press.
    static var tile: TouchTilePress {
        TouchTilePress()
    }

    /// A tile's ground and press; a `lit` one stands on the quiet well with no edge.
    static func tile(lit: Bool) -> TouchTilePress {
        TouchTilePress(lit: lit)
    }
}

public extension ButtonStyle where Self == CardButtonStyle {
    /// A card's button of `kind`, in `look`; a `page`'s own (an empty or unread page's one action) has strong words and more room.
    static func card(_ kind: ButtonKind, look: Look, outlined: Bool = false, page: Bool = false) -> CardButtonStyle {
        CardButtonStyle(kind: kind, look: look, outlined: outlined, page: page)
    }
}

public extension View {
    /// The room a finger needs round what this draws: at least a bar's height tall and wide (44 pt), pressed anywhere in it,
    /// whatever is drawn.
    func touchTarget() -> some View {
        frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar).contentShape(Rectangle())
    }

    /// The same room to the finger and none to the layout: what this draws keeps its own size and place, and is pressed anywhere
    /// in a box at least a bar's height tall and wide (44 pt) centred on it. For what stands in a row or a bar whose height the
    /// larger box would change.
    func touchReach() -> some View {
        contentShape(TouchReach())
    }
}

/// What ``SwiftUI/View/touchReach()`` is pressed in: the view's own box, grown about its middle to at least a bar's height each way.
struct TouchReach: Shape {
    func path(in rect: CGRect) -> Path {
        Path(Self.reach(rect))
    }

    static func reach(_ rect: CGRect) -> CGRect {
        rect.insetBy(dx: min(0, (rect.width - Look.Size.bar) / 2), dy: min(0, (rect.height - Look.Size.bar) / 2))
    }
}

/// What a kit press is built on: whether its answer shows, told from the moment the finger lands (``TouchDown``; a scroll view's
/// wait to tell a tap from a scroll or not) until it lifts or travels, and how the answer changes (``TouchMotion/release(pressed:reduced:)``:
/// at once as it comes, over `fast` as it goes). `label` draws the control with both. A press that `claims` its touch is its own
/// inside a pressable row, which then shows no fill; a row's own press claims nothing. Under a button the landing only `bridges`
/// the wait until the button says it is pressed, and is let go after ``RowPressLook/bridge``; under what is no button (a row that
/// taps through `onTapGesture`) nothing takes over from it, so it holds until the finger lifts or travels.
struct FingerPress<Label: View>: View {
    let pressed: Bool
    var claims = true
    var held = false
    var opens = true
    var bridges = true
    @ViewBuilder let label: (_ shows: Bool, _ release: Animation?) -> Label
    @State private var down = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let shows = RowPressLook.shows(down: down, pressed: pressed, held: held, enabled: isEnabled && opens)
        label(shows, TouchMotion.release(pressed: shows, reduced: reduced))
            .gesture(TouchDown(claims: claims) { landed in down = landed })
            .onChange(of: pressed) { _, now in
                if !now { down = false }
            }
            .onDisappear { down = false }
            .task(id: down) {
                guard down, bridges else { return }
                try? await Task.sleep(for: .seconds(RowPressLook.bridge))
                if !Task.isCancelled { down = false }
            }
    }
}
