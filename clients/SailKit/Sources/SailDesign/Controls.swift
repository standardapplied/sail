import SailAPI
import SailVT

/// The focus halo around a button's box: a 3 pt ring in `ring`, after a 1 pt gap in `gap` (the
/// canvas, so the ring never touches a filled button's fill), following its corners.
public struct Halo: Equatable, Sendable {
    public static let width = 3.0
    public static let gapWidth = 1.0
    /// How far past the box the halo reaches.
    public static let reach = gapWidth + width

    public let ring: Tint
    public let gap: Tint

    public init(ring: Tint, gap: Tint) {
        self.ring = ring
        self.gap = gap
    }
}

/// A spinner's two inks: the ring and the turning arc.
public struct SpinnerInk: Equatable, Sendable {
    public let track: Tint
    public let arc: Tint

    public init(track: Tint, arc: Tint) {
        self.track = track
        self.arc = arc
    }

    /// Every wait in progress, turning, pulsing or still (a spinner, a chat's working glyph and
    /// dots, a state's square, a reconnecting square): the accent on the strong hairline (the owner,
    /// 29 Nov). `info` is for information, never a wait. A filled button's own spinner is in its
    /// label's ink instead, so it reads on the fill.
    public static func working(_ look: Look) -> SpinnerInk {
        SpinnerInk(track: look.separatorStrong, arc: Tint(look.accent))
    }
}

/// The Sail look's button kinds, as the component sheet draws them.
public enum ButtonKind: CaseIterable, Sendable {
    case primary, secondary, quiet, destructive, destructiveQuiet
}

/// Height, side padding, the label's style and corners, small to large.
public struct ButtonSize: Equatable, Sendable {
    public let height: Double
    public let padding: Double
    public let label: TextStyle<TextFace.Sans>
    public let radius: Double

    public static let small = ButtonSize(height: 26, padding: 10, label: .small, radius: Look.Corner.control)
    public static let regular = ButtonSize(height: 32, padding: 14, label: .label, radius: Look.Corner.control)
    public static let large = ButtonSize(height: 36, padding: 18, label: .body, radius: Look.Corner.control)
    /// A button under a finger: as tall as the least a finger needs.
    public static let touch = ButtonSize(height: Look.touchTarget, padding: 18, label: .body, radius: Look.Corner.control)
    /// A tree row's ⋯: 20 pt inside its 24 pt row, as the mockup's `.act`.
    public static let row = ButtonSize(height: 20, padding: 4, label: .small, radius: Look.Corner.mark)

    /// A leading icon or the spinner, and the gaps after them and before a shortcut hint.
    public static let mark = 14.0, markGap = 6.0, hintGap = 8.0

    /// An icon-only button's SF Symbol, and the ⋯ drawn as three dots: their size and their pitch.
    public static let icon = 15.0
    /// The shortcut hint's opacity.
    public static let hintOpacity = 0.7
    /// A pop-up's chevron after its label, in the hint's place.
    public static let chevron = 11.0

    /// The box's width for a label, a leading icon or spinner and a trailing hint of these widths: the
    /// padding inside the 1 pt edge on each side.
    public func width(label: Double, mark: Bool, hint: Double?) -> Double {
        2 * (padding + Look.hairline) + label + (mark ? Self.mark + Self.markGap : 0) + (hint.map { Self.hintGap + $0 } ?? 0)
    }

    /// This size in `radius` corners: a button near the edge of a rounder box (`Look.Corner.inside`).
    public func rounded(_ radius: Double) -> ButtonSize {
        ButtonSize(height: height, padding: padding, label: label, radius: radius)
    }
}

/// What a button is doing.
public struct ButtonState: Equatable, Sendable {
    public var enabled = true
    public var hovered = false
    public var pressed = false
    public var focused = false
    public var busy = false

    public init(enabled: Bool = true, hovered: Bool = false, pressed: Bool = false, focused: Bool = false, busy: Bool = false) {
        self.enabled = enabled
        self.hovered = hovered
        self.pressed = pressed
        self.focused = focused
        self.busy = busy
    }
}

/// How a button of `kind` is drawn in `state`: no hover or press while disabled or in flight;
/// hover on a bordered kind turns its edge to ink (Mast), or to the error colour on a
/// destructive-quiet one, which takes no pressed fill; a quiet one takes the hover fill, Mast's
/// icon button's, and every quiet control drawn by hand takes its fill from here.
public struct ButtonPaint: Equatable, Sendable {
    public let fill: Tint?
    public let edge: Tint?
    public let label: Tint
    public let strong: Bool
    public let opacity: Double
    public let halo: Halo?
    public let spinner: SpinnerInk

    public init(_ kind: ButtonKind, _ state: ButtonState, look: Look) {
        let hovered = state.enabled && !state.busy && (state.hovered || state.pressed)
        let pressed = state.enabled && state.pressed && !state.busy
        func by(_ rest: RGB, _ hover: RGB, _ press: RGB) -> Tint {
            Tint(pressed ? press : hovered ? hover : rest)
        }
        switch kind {
        case .primary:
            (fill, edge, label, strong) = (by(look.accent, look.accentHover, look.accentPressed), nil, Tint(look.onAccent), true)
            spinner = SpinnerInk(track: Tint(look.onAccent, alpha: 0.35), arc: Tint(look.onAccent))
        case .destructive:
            (fill, edge, label, strong) = (by(look.error, look.errorHover, look.errorPressed), nil, Tint(look.onError), true)
            spinner = SpinnerInk(track: Tint(look.onError, alpha: 0.35), arc: Tint(look.onError))
        case .secondary:
            (fill, edge, label, strong) = (pressed ? look.fillPressed : Tint(look.surface), hovered ? look.text : look.separatorStrong, look.text, false)
            spinner = .working(look)
        case .quiet:
            (fill, edge, label, strong) = (pressed ? look.fillPressed : hovered ? look.fillHover : nil, nil, hovered ? look.text : look.textSecondary, false)
            spinner = .working(look)
        case .destructiveQuiet:
            (fill, edge, label, strong) = (Tint(look.surface), hovered ? Tint(look.error) : look.separatorStrong, Tint(look.error), false)
            spinner = .working(look)
        }
        opacity = state.enabled ? 1 : Look.dim
        halo = state.focused && state.enabled ? Halo(ring: look.focusHalo, gap: Tint(look.canvas)) : nil
    }
}

/// A text field's two sizes: the small one is the sidebar's search, on the canvas.
public struct FieldSize: Equatable, Sendable {
    public let height: Double
    public let inset: Double
    public let text: TextStyle<TextFace.Sans>

    public static let regular = FieldSize(height: 32, inset: 10, text: .label)
    public static let small = FieldSize(height: 28, inset: 8, text: .small)
    /// The welcome's one field, as tall as a large button.
    public static let large = FieldSize(height: 36, inset: 10, text: .body)
    /// A field under a finger: as tall as the least a finger needs.
    public static let touch = FieldSize(height: Look.touchTarget, inset: 12, text: .body)
    /// A tree row's name field, in the row's own place: 22 pt in its 24 pt row, the name's own style.
    public static let row = FieldSize(height: 22, inset: 6, text: .label)

    /// The gap between the eyebrow, the box and the line under it.
    public static let gap = 6.0
    /// The glyph before the host in the welcome's chip: its room and the size it is drawn at.
    public static let mark = 14.0

    /// Where the text starts: the inset inside the 1 pt edge.
    public var textInset: Double {
        inset + Look.hairline
    }
}

/// What a text field is doing; `failed` is a refusal shown under it.
public struct FieldState: Equatable, Sendable {
    public var enabled = true
    public var hovered = false
    public var editing = false
    public var failed = false

    public init(enabled: Bool = true, hovered: Bool = false, editing: Bool = false, failed: Bool = false) {
        self.enabled = enabled
        self.hovered = hovered
        self.editing = editing
        self.failed = failed
    }
}

/// How a text field is drawn, every field the app has: at rest the neutral hairline the chat box
/// has, under the pointer the tertiary ink, while it holds the keys the accent's 1 pt edge inside
/// the box and no halo, as the caret: the accent marks where the keys go; a refusal keeps the
/// error colour, edited or not. Disabled, only the box dims; the eyebrow and the line under it
/// stay readable.
public struct FieldPaint: Equatable, Sendable {
    public let fill: Tint
    public let edge: Tint
    public let eyebrow: Tint
    public let boxOpacity: Double

    public init(_ size: FieldSize, _ state: FieldState, look: Look) {
        fill = Tint(size == .small ? look.canvas : look.surface)
        let editing = state.enabled && state.editing
        edge = state.failed ? Tint(look.error) : editing ? Tint(look.accent) : state.enabled && state.hovered ? look.textTertiary : look.separatorStrong
        eyebrow = state.failed ? Tint(look.error) : editing ? look.text : look.textTertiary
        boxOpacity = state.enabled ? 1 : Look.dim
    }

    /// The chat box's edge, the one quiet field: it is the page's one place to type, so holding the
    /// keys is no news there, and its edge stays a resting field's, focused or not.
    public static func quiet(look: Look) -> Tint {
        FieldPaint(.regular, FieldState(), look: look).edge
    }
}

/// A workspace's, a template's or a shell's state: said in words where a row says it, only when it
/// is not running, and drawn as a square where a row shows one; starting, stopping, deleting,
/// creating and building pulse.
public enum RunState: CaseIterable, Sendable {
    case running, starting, stopping, deleting, creating, stopped, paused, incomplete, noTemplate, building, buildFailed
    /// A workspace listed but never made: grey, as stopped.
    case notCreated
    /// A workspace whose instance is in Incus's error state.
    case error
    /// A state this app does not know.
    case unknown
    /// A terminal of This Mac whose session ended, its pane kept: grey, as stopped.
    case ended

    public var label: String {
        switch self {
        case .running: "Running"
        case .starting: "Starting"
        case .stopping: "Stopping"
        case .deleting: "Deleting"
        case .creating: "Creating"
        case .stopped: "Stopped"
        case .paused: "Paused"
        case .incomplete: "Not whole"
        case .noTemplate: "No template"
        case .building: "Building"
        case .buildFailed: "Build failed"
        case .notCreated: "Not created"
        case .error: "Error"
        case .unknown: "Unknown"
        case .ended: Said.ended(nil)
        }
    }

    public var pulses: Bool {
        [.starting, .stopping, .deleting, .creating, .building].contains(self)
    }

    /// Something failed: its square and its words in crimson.
    public var failed: Bool {
        [.incomplete, .buildFailed, .error].contains(self)
    }

    /// The state in words where a row says it: none while running, the ordinary state.
    public var said: String? {
        self == .running ? nil : label
    }
}

public extension RunState {
    /// The state a workspace in `state` shows, with `busy` under way on it: what its row says,
    /// and its square where a client draws one.
    static func of(_ state: Open<WorkspaceState>, busy: WorkspacesModel.Action?) -> RunState {
        switch busy {
        case .stop?: return .stopping
        case .delete?: return .deleting
        case nil: break
        }
        return switch state {
        case .known(.running): .running
        case .known(.stopped): .stopped
        case .known(.frozen): .paused
        case .known(.notCreated): .notCreated
        case .known(.incomplete): .incomplete
        case .known(.error): .error
        case .unknown: .unknown
        }
    }
}

/// How a state is drawn: its words' ink, and its square: an outline while running, the ordinary
/// state, else filled: grey once stopped or ended, crimson when failed, the working ink of one under
/// way, which pulses, as every wait.
public struct RunPaint: Equatable, Sendable {
    public let text: Tint
    public let square: Tint
    public let hollow: Bool

    public init(_ state: RunState, look: Look) {
        text = state.failed ? Tint(look.error) : look.textTertiary
        hollow = state == .running
        square = switch state {
        case .starting, .stopping, .deleting, .creating, .building: SpinnerInk.working(look).arc
        case .paused, .noTemplate: Tint(look.warning)
        case .incomplete, .buildFailed, .error: Tint(look.error)
        case .running, .stopped, .notCreated, .unknown, .ended: look.textTertiary
        }
    }
}

/// How long ago something was, as the app says it everywhere ("listed 4 min ago"): seconds under a
/// minute, then minutes, hours and days, whole and rounded down; "just now" under a second, and for
/// a time a clock put ahead.
public enum Ago {
    public static func said(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        switch whole {
        case ..<1: return "just now"
        case ..<60: return "\(whole) s ago"
        case ..<3600: return "\(whole / 60) min ago"
        case ..<86400: return "\(whole / 3600) h ago"
        default: return "\(whole / 86400) d ago"
        }
    }
}

/// Where a line of text sits, as the design's browser sets it. Its ascent and descent are rounded to
/// whole points and the line box's leading split in two, the half above rounded down; so a 10 pt
/// mono label in a 10 pt line has its baseline 8 pt under the line's top, not 10.2.
public enum TextLine {
    /// JetBrains Mono's ascent and descent, in ems (hhea, typo and win agree: 1020 and 300).
    public static let monoAscent = 1.02, monoDescent = 0.30

    /// The baseline of `points` text with this ascent and descent (in ems) in a line box
    /// `lineHeight` tall (nil: the font's own height) whose top is at `top`.
    public static func baseline(top: Double, points: Double, lineHeight: Double? = nil, ascent: Double = monoAscent, descent: Double = monoDescent) -> Double {
        let above = (ascent * points).rounded(), below = (descent * points).rounded()
        return top + above + (((lineHeight ?? above + below) - above - below) / 2).rounded(.down)
    }

    /// A line of `points` text at the font's own height, its ascent and descent rounded.
    public static func height(points: Double, ascent: Double = monoAscent, descent: Double = monoDescent) -> Double {
        (ascent * points).rounded() + (descent * points).rounded()
    }

    /// How far to raise text set in lines `lineHeight` tall (AppKit puts its baseline `descent`
    /// above the line's foot) to stand where the browser puts it, with the font's ascent and
    /// descent in points.
    public static func centring(lineHeight: Double, ascent: Double, descent: Double) -> Double {
        let above = ascent.rounded(), below = descent.rounded()
        return lineHeight - descent - (above + ((lineHeight - above - below) / 2).rounded(.down))
    }

    /// A baseline on the device's pixel grid, as the browser lays text: rounded down to a whole
    /// pixel at `scale` pixels a point.
    public static func snapped(_ baseline: Double, scale: Double) -> Double {
        (baseline * scale).rounded(.down) / scale
    }
}

/// The quiet scroller, after Mast's terminal scrollbar (`components.css` `.term-scrollbar`): a
/// 12 pt overlay track inset 4 pt top and bottom, drawing nothing of its own; a 6 pt thumb in
/// 3 pt corners, 3 pt from the edge, in the look's text at 35 %, and 55 % hovered or dragged.
public enum ScrollerStyle {
    public static let track = 12.0, thumb = 6.0, radius = Look.Corner.full(thumb), edge = 3.0, inset = 4.0
    public static let rest = 0.35, active = 0.55

    /// The thumb's ink in `look`, hovered or dragged (`active`) or at rest.
    public static func ink(_ look: Look, active: Bool) -> Tint {
        Tint(look.text.rgb, alpha: active ? Self.active : rest)
    }
}
