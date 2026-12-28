import SailDesign
import SwiftUI

/// How a row's pressed fill sits in the row: how far it stands in from the row's leading and trailing edges, and its corner.
public struct RowFit: Equatable, Sendable {
    public let margin: Double
    public let corner: Double

    public init(margin: Double, corner: Double) {
        self.margin = margin
        self.corner = corner
    }

    /// A row as wide as its page (Home's, a channel's threads, the drawer's, Terminals'): the fill stands in from the screen's edges
    /// with a small continuous corner, as Slack's rows and the menu card's do.
    public static let list = RowFit(margin: TouchMenu.rowInset, corner: TouchMenu.rowCorner)
    /// A row of a card (Settings, Account): edge to edge of the row, the card's own shape clipping it.
    public static let card = RowFit(margin: 0, corner: 0)
    /// A row already inset where it stands (a menu card's row, the task line on its well): the row's own frame, with the corner.
    public static let inPlace = RowFit(margin: 0, corner: TouchMenu.rowCorner)
    /// A row whose words stand in a column already inset from the page's or the card's edges (a sheet's list, the `@` list, a message's
    /// sub-threads): the fill reaches a step past the words at each side, so they keep their line and the fill stands clear of them.
    public static let reaching = RowFit(margin: -TouchMenu.rowInset, corner: TouchMenu.rowCorner)
}

/// What a row stands on while no finger is on it: nothing; the quiet well (the view shown now in a menu, the task line); or the chosen
/// fill (the place shown beside the list, the Inbox's item open). It takes the press's own shape, and a finger on it draws the pressed
/// fill in its place, never over it.
public enum RowRest: Sendable {
    case bare, well, chosen
}

/// The one press of every list row on the phone (owner, 28 Dec, after Slack's rows): the design's pressed fill under the whole row,
/// edge to edge of its target in its ``RowFit``, its words and glyphs unchanged, nothing moving or scaling. The fill is there the
/// moment the finger lands, a scroll view's wait or not (``TouchDown``), and goes as the touch becomes a scroll; once the finger lifts
/// it eases out over the design's fade, and under Reduce Motion it comes and goes with no ease. A row that is the one shown now rests
/// on its rest (``RowRest``) in the same shape. A row that cannot be pressed shows no fill; how it says so (dimmed words) is the row's own. `id` names the row for a frame that holds
/// it pressed (``EnvironmentValues/heldRow``).
///
/// A row that is not a button (it holds buttons of its own, or a list's row taps through `onTapGesture`) takes the same press through
/// ``SwiftUI/View/rowPress(_:rest:id:opens:)``.
public struct RowPress: ButtonStyle {
    let fit: RowFit
    let rest: RowRest
    let id: String?

    public init(_ fit: RowFit = .list, rest: RowRest = .bare, id: String? = nil) {
        self.fit = fit
        self.rest = rest
        self.id = id
    }

    public func makeBody(configuration: Configuration) -> some View {
        RowPressed(fit: fit, rest: rest, id: id, pressed: configuration.isPressed) { configuration.label }
    }
}

public extension ButtonStyle where Self == RowPress {
    /// A list row's press, as wide as its page.
    static var row: RowPress {
        RowPress()
    }

    /// A row's press in `fit`, on its `rest`, named `id` for a frame.
    static func row(_ fit: RowFit = .list, rest: RowRest = .bare, id: String? = nil) -> RowPress {
        RowPress(fit, rest: rest, id: id)
    }
}

public extension View {
    /// The row press on a row that is not itself a button: the fill from the finger's landing to its lifting or travelling. A row
    /// that opens nothing just now (`opens` false) shows none.
    func rowPress(_ fit: RowFit = .list, rest: RowRest = .bare, id: String? = nil, opens: Bool = true) -> some View {
        RowPressed(fit: fit, rest: rest, id: id, pressed: false, opens: opens) { self }
    }
}

/// What the press decides, apart from how it draws.
enum RowPressLook {
    /// Whether the fill shows: the finger is down (as it landed, or as the button holds it), or a frame holds the row; never on a row
    /// that cannot be pressed.
    static func shows(down: Bool, pressed: Bool, held: Bool, enabled: Bool) -> Bool {
        enabled && (down || pressed || held)
    }

    /// The fill under the row: pressed (in place of its rest, never over it), or its rest's, or none. A pressed row takes the
    /// quiet chosen fill, a step lighter than a control's press (owner, 28 Dec: the control's was too dark for a whole row); a row
    /// that rests on the chosen fill takes the control's, so its press still shows.
    static func fill(shows: Bool, rest: RowRest, in look: Look) -> Tint? {
        if shows { return rest == .chosen ? look.fillPressed : look.fillChosen }
        return switch rest {
        case .bare: nil
        case .well: look.fillWell
        case .chosen: look.fillChosen
        }
    }

    /// How the fill changes: at once as it comes, easing out as it goes; at once both ways under Reduce Motion.
    static func easing(shows: Bool, reduced: Bool) -> Animation? {
        shows || reduced ? nil : .easeOut(duration: Look.Timing.fade)
    }

    /// How long the finger's landing alone holds the fill. The landing only bridges the scroll view's wait before a button shows
    /// itself pressed; after it the button's own pressed state holds the fill, so a landing whose lifting was never heard (a row
    /// remade or covered under the finger) can never leave a row filled.
    static let bridge = 0.4

    /// Whether the row named `id` is the one a frame holds pressed.
    static func isHeld(_ id: String?, by held: String?) -> Bool {
        guard let id else { return false }
        return id == held
    }
}

/// A row and its fill, which shows while the finger is on it.
struct RowPressed<Label: View>: View {
    let fit: RowFit
    let rest: RowRest
    let id: String?
    let pressed: Bool
    var opens = true
    @ViewBuilder let label: () -> Label
    @State private var down = false
    @Environment(\.look) private var look
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.heldRow) private var held

    var body: some View {
        let shows = RowPressLook.shows(down: down, pressed: pressed, held: RowPressLook.isHeld(id, by: held), enabled: isEnabled && opens)
        let tint = RowPressLook.fill(shows: shows, rest: rest, in: look)
        label()
            .background {
                RoundedRectangle(cornerRadius: fit.corner, style: .continuous)
                    .fill(tint.map { Color($0) } ?? Color.clear)
                    .padding(.horizontal, fit.margin)
                    .animation(RowPressLook.easing(shows: shows, reduced: reduced), value: shows)
            }
            .gesture(TouchDown { landed in down = landed })
            .onChange(of: pressed) { _, now in
                if !now { down = false }
            }
            .onDisappear { down = false }
            .task(id: down) {
                guard down else { return }
                try? await Task.sleep(for: .seconds(RowPressLook.bridge))
                if !Task.isCancelled { down = false }
            }
    }
}

private struct HeldRowKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

public extension EnvironmentValues {
    /// The row a frame holds pressed, by the `id` its press was given: set by the demo at its root for a frame of a pressed row; nil
    /// in the app.
    var heldRow: String? {
        get { self[HeldRowKey.self] }
        set { self[HeldRowKey.self] = newValue }
    }
}
