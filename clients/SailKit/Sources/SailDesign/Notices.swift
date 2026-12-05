#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import SailVT

/// A banner's tone: what it tells, in Mast's status colours, never the accent.
public enum BannerTone: CaseIterable, Sendable {
    case info, warning, error

    /// Its 16 pt mark.
    public var icon: LineIcon {
        switch self {
        case .info: .info
        case .warning: .warning
        case .error: .error
        }
    }
}

/// How a banner is drawn: the tone mixed 8% into the surface, a 35% edge in the tone, the mark in
/// the tone; the title in ink and the line under it secondary.
public struct BannerPaint: Equatable, Sendable {
    public let fill: RGB
    public let edge: Tint
    public let mark: Tint

    public init(_ tone: BannerTone, look: Look) {
        let ink = switch tone {
        case .info: look.info
        case .warning: look.warning
        case .error: look.error
        }
        fill = look.surface.blended(toward: ink, by: 0.08)
        edge = Tint(ink, alpha: 0.35)
        mark = Tint(ink)
    }

    /// A notice with nothing to warn of, drawn quietly: the surface, the separator for its edge, and
    /// its mark in secondary ink.
    public init(quiet look: Look) {
        fill = look.surface
        edge = look.separator
        mark = look.textSecondary
    }
}

/// An empty state's tile: the surface with an 8 pt grid, its edge solid when the place is only
/// empty and dashed in the strong separator when something is missing.
public struct EmptyTilePaint: Equatable, Sendable {
    public static let size = 56.0, grid = 8.0
    /// How far inside its frame, over and under, an empty list's words stand.
    public static let around = 52.0

    public let fill: Tint
    public let edge: Tint
    public let dashed: Bool
    public let grid: Tint
    public let ink: Tint

    public init(missing: Bool, look: Look) {
        fill = Tint(look.surface)
        edge = missing ? look.separatorStrong : look.separator
        dashed = missing
        grid = look.gridLine
        ink = look.textSecondary
    }
}

/// How a tooltip looks and when it shows, in one place so its look can change in one place: a
/// small card on the look's own pop surface (light in light, dark in dark) in a control's corners, a
/// hairline in the separator, the raised shadow (`Look.Shadow.raised`); 8 pt over and under its line and 11 beside it; the words in the display serif,
/// upright, at the label's size in the text colour, a key after them as a key hint in the quiet colour,
/// 10 pt on, the capitals of both centred on the card's middle; 4 pt from its control. It shows
/// after the pointer rests `Look.Timing.tooltipDelay`, at once for another control within
/// `tooltipWarm` of the last going, fading in over `fade` as it rises 2 pt. Its paddings are its
/// own and no steps of the layout scale: 11 beside the line and 10 before a key, as the design's
/// card measures them.
public enum TooltipStyle {
    public static let radius = Look.Corner.control, vertical = 8.0, horizontal = 11.0, gap = 4.0
    public static let words = TextStyle.label, key = TextStyle.key, hintGap = 10.0
    public static let rise = 2.0

    public static func ground(_ look: Look) -> Tint {
        Tint(look.surfacePop)
    }

    public static func edge(_ look: Look) -> Tint {
        look.separator
    }

    public static func ink(_ look: Look) -> Tint {
        look.text
    }

    public static func keyInk(_ look: Look) -> Tint {
        look.textTertiary
    }
}

/// A toast's measures, as the design's mock draws it: `width` wide at most, less in a narrower
/// tab; `inset` from the tab's bottom and trailing edges, `between` two of a stack that shows
/// `most`; inside its hairline `beside` its words and `over` and under them, `gap` between its
/// words, its action and its close; what is happening in `words`, how far in `detail`, each on
/// `rows` rows at most, which hold whole the longest sentence a failure says today beside Try
/// Again and a close; it comes with the one `rise` the kit has. `over` and `gap` are the mock's own and no steps of the layout
/// scale.
public enum ToastMeasure {
    public static let width = 340.0, most = 3, rows = 4
    public static let inset = Look.Space.l, between = Look.Space.s
    public static let beside = Look.Space.m, over = 10.0, gap = 10.0
    public static let words: TextStyle<TextFace.Sans> = .label, detail: TextStyle<TextFace.Sans> = .small
    public static let rise = TooltipStyle.rise
}

/// Where a tooltip shows: under its anchor, centred; above when the screen has no room below;
/// beside it for a rail item. Always inside the screen's visible frame. Screen points, y up.
public struct TooltipPlacement: Equatable, Sendable {
    /// Where the chip stands from its control on screen.
    public enum Side: Sendable {
        case below, above, right, left
    }

    /// The chip is kept this far inside the window.
    public static let windowInset = 10.0

    public let frame: CGRect
    public let side: Side

    /// The chip `chip` big for a control at `anchor`: below it, or above when the screen has no room
    /// below; beside it (to its right, to its left right to left) for a rail item. It stays 10 pt
    /// inside the window, as the design keeps it, and then inside the screen; a chip too tall for
    /// the room on either side stays inside the screen over its control.
    public init(chip: CGSize, anchor: CGRect, window: CGRect, screen: CGRect, beside: Bool, rightToLeft: Bool = false, gap: Double = TooltipStyle.gap) {
        let width = Double(chip.width), height = Double(chip.height)
        let inside = window.insetBy(dx: Self.windowInset, dy: Self.windowInset)
        func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
            max(low, min(value, max(low, high)))
        }
        func across(_ value: Double) -> Double {
            clamp(clamp(value, Double(inside.minX), Double(inside.maxX) - width), Double(screen.minX), Double(screen.maxX) - width)
        }
        func up(_ value: Double) -> Double {
            clamp(clamp(value, Double(inside.minY), Double(inside.maxY) - height), Double(screen.minY), Double(screen.maxY) - height)
        }
        if beside {
            let x = rightToLeft ? Double(anchor.minX) - gap - width : Double(anchor.maxX) + gap
            let y = up(Double(anchor.midY) - height / 2)
            frame = CGRect(x: clamp(x, Double(screen.minX), Double(screen.maxX) - width), y: y, width: width, height: height)
            side = rightToLeft ? .left : .right
            return
        }
        let below = Double(anchor.minY) - gap - height
        side = below >= Double(screen.minY) ? .below : .above
        let y = clamp(side == .below ? below : Double(anchor.maxY) + gap, Double(screen.minY), Double(screen.maxY) - height)
        let x = across(Double(anchor.midX) - width / 2)
        frame = CGRect(x: x, y: y, width: width, height: height)
    }
}

/// The conversation's paints that are a tone at a strength of their own and no token of the
/// contract (clients/DESIGN.md): each stays only until the spec its comment names takes it away,
/// and nothing is added here.
public enum ConversationPaint {
    /// Goes with `sail-app-chosen-is-neutral-everywhere`: a card that needs the person takes a 1 pt `accent` edge.
    public static func needsEdge(_ look: Look) -> Tint {
        Tint(look.error, alpha: 0.45)
    }

    /// Goes with `sail-app-chosen-is-neutral-everywhere`: no ring round a card that needs the person.
    public static func needsRing(_ look: Look) -> Tint {
        Tint(look.error, alpha: 0.1)
    }

    /// Goes with `sail-app-the-conversation-is-set-from-the-system`: a failed card says so in `error` words and is not tinted.
    public static func failedFill(_ look: Look) -> Tint {
        Tint(look.surface.blended(toward: look.error, by: 0.05))
    }

    /// Goes with `sail-app-the-conversation-is-set-from-the-system`: a failed card keeps the card's own hairline.
    public static func failedEdge(_ look: Look) -> Tint {
        Tint(look.error, alpha: 0.35)
    }

    /// Goes with `sail-app-the-conversation-is-set-from-the-system`: one card recipe, with no foot of its own.
    public static func foot(_ look: Look) -> Tint {
        Tint(look.surface.blended(toward: look.text.rgb, by: 0.02))
    }

    /// Goes with `sail-app-chosen-is-neutral-everywhere`: a harness's chip is neutral.
    public static func chipFill(_ look: Look) -> Tint {
        Tint(look.accentText, alpha: 0.13)
    }

    /// Goes with `sail-app-chosen-is-neutral-everywhere`: a harness's chip is neutral.
    public static func chipEdge(_ look: Look) -> Tint {
        Tint(look.accentText, alpha: 0.26)
    }

    /// Goes with `sail-app-chosen-is-neutral-everywhere`: a link is ink on a 1 pt `accent` underline.
    public static func linkUnderline(_ look: Look) -> Tint {
        Tint(look.accentText, alpha: 0.35)
    }
}
