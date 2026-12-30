/// A form's measures (DESIGN-SYSTEM.md sections 3.5 and 5, TextField): its column of fields no wider than a readable measure; its
/// fields a control's room apart inside a section and its sections a box's apart; a text area's box, a field's with many lines, from
/// its least lines to its most, then it scrolls, its text as far from the box's top as a one-line field's is.
public enum FormMeasure {
    /// The widest a form's column stands.
    public static let column = Look.readableWidth
    /// A field to the next in its section, and a section to the next.
    public static let between = Look.Space.l, sections = Look.Space.x3l
    /// A section's words to its first field.
    public static let underHead = Look.Space.m
    /// How many lines of its text a text area shows before it grows, and where it stops growing and scrolls.
    public static let areaLines = (least: 5, most: 12)
    /// A text area's text from its box's top and foot: what centres one line in a one-line field of the same size.
    public static func areaInset(_ size: FieldSize) -> Double {
        (size.height - size.text.lineHeight) / 2
    }

    /// The room a text view keeps before and after each line of its own accord, which a text area takes off so its words start
    /// where a field's do.
    public static let editorSides = 5.0
}

/// A switch's measures: a small track with its thumb 2 inside it, and its words after it.
public enum SwitchMeasure {
    public static let track = (width: 28.0, height: 16.0), inset = 2.0
    /// The thumb's side, and how far it travels from off to on.
    public static let thumb = track.height - 2 * inset, travel = track.width - track.height
    /// The track to its words.
    public static let gap = Look.Space.s
}

/// How a switch is drawn (DESIGN-SYSTEM.md section 3.2: a switch that is on is `inverse`, never flare): off, a `well-2` track under
/// the control edge with its thumb in `ink-3`; on, the track `inverse` and its thumb `on-inverse`. Under the pointer its edge steps to
/// `line-3` off and its fill to the inverse's hover on; off, it is dimmed and takes no hover. The focus ring is the ink, for the keys.
public struct SwitchPaint: Equatable, Sendable {
    public let track: Tint
    public let edge: Tint?
    public let thumb: Tint
    public let opacity: Double
    public let halo: Halo?

    public init(on: Bool, _ state: ButtonState, look: Look) {
        let hovered = state.enabled && (state.hovered || state.pressed)
        track = on ? (state.enabled && state.pressed ? look.inversePressed : hovered ? look.inverseHover : Tint(look.inverse)) : look.fillWellStrong
        edge = on ? nil : hovered ? look.separatorDashed : look.separatorStrong
        thumb = on ? Tint(look.onInverse) : look.textTertiary
        opacity = state.enabled ? 1 : Look.dim
        halo = state.focused && state.enabled ? Halo(ring: look.focus, gap: Tint(look.canvas)) : nil
    }
}

/// The pasteboard types (nspasteboard.org) that tell clipboard managers and history neither to show nor to keep what is copied: what a
/// credential shown once is copied with, on the Mac and the phone alike.
public enum CredentialMarks {
    public static let concealed = "org.nspasteboard.ConcealedType", transient = "org.nspasteboard.TransientType"
}
