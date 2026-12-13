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

/// Height, side padding, the label's style and corners, small to large. The side padding is the
/// component's own and no step of the layout scale: it grows with the label, 10, 14 and 18 pt, so
/// a button's sides stay in one proportion to its height (28, 32, 36) at every size.
public struct ButtonSize: Equatable, Sendable {
    public let height: Double
    public let padding: Double
    public let label: TextStyle<TextFace.Sans>
    public let radius: Double

    public static let small = ButtonSize(height: Look.Size.controlSmall, padding: 10, label: .small, radius: Look.Corner.control)
    public static let regular = ButtonSize(height: Look.Size.controlRegular, padding: 14, label: .label, radius: Look.Corner.control)
    public static let large = ButtonSize(height: Look.Size.controlLarge, padding: 18, label: .body, radius: Look.Corner.control)
    /// A button under a finger: as tall as the least a finger needs.
    public static let touch = ButtonSize(height: Look.touchTarget, padding: 18, label: .body, radius: Look.Corner.control)
    /// A tree row's ⋯: 20 pt inside its 24 pt row, as the mockup's `.act`.
    public static let row = ButtonSize(height: Look.Size.controlRow, padding: Look.Space.xs, label: .small, radius: Look.Corner.mark)

    /// A leading icon or the spinner, and the gaps after them and before a shortcut hint: a mark
    /// stands 6 pt before its label, nearer than two controls do, so the two read as one thing.
    public static let mark = 14.0, markGap = 6.0, hintGap = Look.Space.s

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

/// A text field's sizes: the small one is the sidebar's search, on the canvas. The inset is the
/// component's own and no step of the layout scale: 10 pt where the field stands in a form, and
/// 6 pt in a row, where the name it holds must start where the row's name did.
public struct FieldSize: Equatable, Sendable {
    public let height: Double
    public let inset: Double
    public let text: TextStyle<TextFace.Sans>

    public static let regular = FieldSize(height: Look.Size.controlRegular, inset: 10, text: .label)
    public static let small = FieldSize(height: Look.Size.controlSmall, inset: Look.Space.s, text: .small)
    /// The welcome's one field, as tall as a large button.
    public static let large = FieldSize(height: Look.Size.controlLarge, inset: 10, text: .body)
    /// A field under a finger: as tall as the least a finger needs.
    public static let touch = FieldSize(height: Look.touchTarget, inset: Look.Space.m, text: .body)
    /// A tree row's name field, in the row's own place: a row's control in its row, the name's own style.
    public static let row = FieldSize(height: Look.Size.controlRow, inset: 6, text: .label)

    /// The gap between the eyebrow, the box and the line under it: nearer than two controls
    /// stand, so the three read as one field.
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
        case .start?: return .starting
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
        seconds.rounded(.down) < 1 ? "just now" : span(seconds) + " ago"
    }

    /// As a list's row says it at its line's end, where "ago" goes without saying: "30 s", "1 min", "2 d"; "now" under a second,
    /// and for a time a clock put ahead.
    public static func short(_ seconds: Double) -> String {
        seconds.rounded(.down) < 1 ? "now" : span(seconds)
    }

    /// A length of time in those units, whole and rounded down: "39 s", "6 min", "1 h", "2 d"; none
    /// under nought.
    public static func span(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        switch whole {
        case ..<60: return "\(whole) s"
        case ..<3600: return "\(whole / 60) min"
        case ..<86400: return "\(whole / 3600) h"
        default: return "\(whole / 86400) d"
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

/// A keycap, the design's `kbd`: a 10 pt line of `key` with 3 pt above and below it, 5 pt before
/// and after it inside a hairline, and a 2 pt foot that makes it a key.
public enum KeycapSize {
    public static let height = 19.0, padding = 5.0 + Look.hairline, foot = 2.0
}

/// A segment's room either side of its word: in a pane every segment is as wide as the longest
/// word and a small box's padding; in a menu each is its own word's, a point more so three words
/// fill the menu's column.
public enum SegmentsSize {
    public static let pane = Look.Space.s, menu = 9.0
}

/// A link's underline: a hairline, as far under the words' baseline as leaves their descenders
/// clear at `small`.
public enum LinkStyle {
    public static let drop = 3.0, line = Look.hairline
}

/// A check box's check, this far inside its box: the stroke's weight clear of the box's corners.
public enum CheckBoxSize {
    public static let inset = 1.5
}

/// A menu's own measures. `systemPadding`: the system menu's own padding over its first item, 5 pt,
/// which AppKit says nowhere a program can read. `edge`: the one inset of a list of choices: a
/// row's words, a head's avatar and an eyebrow start this far inside the list, and a row's key and
/// a control among the rows end this far inside it; with a popover's 4 pt padding that is 14 pt
/// from the box's edge. `cap`: a row's key hint's box, 16 pt in a 28 pt row. `twoLine`: a two-line
/// row's title's middle and where the line under it starts. `head` and `divider`: an eyebrow's
/// row, and a hairline with 4 pt over and under it. `mostRows`: the most rows a list of
/// choices shows at once, whole, under the eyebrows and dividers over them; a longer one scrolls.
public enum MenuMeasure {
    public static let systemPadding = 5.0, edge = 10.0, cap = 16.0
    public static let twoLine = (titleMiddle: 17.0, aboutTop: 28.0)
    public static let head = 24.0, divider = 9.0
    public static let mostRows = 10
}

/// The user menu's head, as its mockup measures it: the avatar 10 pt under the menu's top, the name
/// 10 pt after it on a 17 pt line, the detail under the name on a 15 pt line.
public enum UserMenuHead {
    public static let top = 10.0, textGap = 10.0, nameLine = 17.0, detailLine = 15.0
}

/// The New Session box, as its mockup measures it: 10 pt under its title, between a refusal and
/// its remedy, between a line's label and its control and over its foot's button, and 6 pt under
/// that button; 14 pt under a kind's settings; a quiet line 7 pt under its hairline.
public enum NewSessionMeasure {
    public static let part = 10.0, settingsFoot = 14.0, quietTop = 7.0, footUnder = 6.0
}
