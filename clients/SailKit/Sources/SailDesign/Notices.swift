#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import SailVT

/// A banner's tone: what it tells, by its glyph and its words; only an error takes a colour, the
/// danger's, on its glyph and its title.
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

/// How a banner is drawn: a neutral well on the surface under a full hairline, never a tint; its
/// mark in the secondary ink and its title in ink, both in the danger colour for an error; the line
/// under the title secondary.
public struct BannerPaint: Equatable, Sendable {
    public let fill: RGB
    public let edge: Tint
    public let mark: Tint
    public let title: Tint

    public init(_ tone: BannerTone, look: Look) {
        fill = look.surface.blended(toward: look.fillWell.rgb, by: look.fillWell.alpha)
        edge = look.separator
        mark = tone == .error ? Tint(look.error) : look.textSecondary
        title = tone == .error ? Tint(look.error) : look.text
    }

    /// A notice with nothing to warn of, drawn quietly: the surface, the separator for its edge, and
    /// its mark in secondary ink.
    public init(quiet look: Look) {
        fill = look.surface
        edge = look.separator
        mark = look.textSecondary
        title = look.text
    }
}

/// An empty state's tile: the surface with an 8 pt grid, its edge solid when the place is only
/// empty and dashed in the dashed line when something is missing.
public struct EmptyTilePaint: Equatable, Sendable {
    public static let size = 56.0, grid = 8.0
    /// A dashed edge's dash and gap.
    public static let dash: [Double] = [3, 2]
    /// How far inside its frame, over and under, an empty list's words stand.
    public static let around = 52.0

    public let fill: Tint
    public let edge: Tint
    public let dashed: Bool
    public let grid: Tint
    public let ink: Tint

    public init(missing: Bool, look: Look) {
        fill = Tint(look.surface)
        edge = missing ? look.separatorDashed : look.separator
        dashed = missing
        grid = look.gridLine
        ink = look.textSecondary
    }
}

/// How a tooltip looks and when it shows, in one place (DESIGN-SYSTEM.md section 5, Tooltip): a card turned over to ink
/// (`inverse`) at a control's corner with the raised shadow, 24 pt tall: its words in the interface's `small` with 3 pt over and
/// under them and 8 beside, in `on-inverse`; a shortcut 8 pt after them in `key`, keys as glyphs, at 60% of that ink; at most 280 pt
/// wide, then it wraps. It stands 6 pt from its control. It shows after the pointer rests `Look.Timing.tooltipDelay`, at once
/// within `tooltipWarm` of the last one going, coming over `tooltipIn` as it travels 2 pt away from its control, and goes over
/// `tooltipOut`.
public enum TooltipStyle {
    public static let radius = Look.Corner.control, vertical = 3.0, horizontal = Look.Space.s, gap = 6.0
    public static let words = TextStyle.small, key = TextStyle.key, hintGap = Look.Space.s
    public static let height = 24.0, widest = 280.0
    public static let rise = Look.Ease.tooltipTravel
    /// The shortcut's strength on the card's ink.
    public static let keyStrength = 0.6

    public static func ground(_ look: Look) -> Tint {
        Tint(look.inverse)
    }

    public static func ink(_ look: Look) -> Tint {
        Tint(look.onInverse)
    }

    public static func keyInk(_ look: Look) -> Tint {
        Tint(look.onInverse, alpha: keyStrength)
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
    public static let rise = Look.Ease.toastRise
}

/// Where a tooltip shows (DESIGN-SYSTEM.md section 5, Tooltip): a rail item's to its trailing side, centred on it; anywhere else
/// under it, centred, and over it when under would leave the window; always `gap` from its control and shifted to stay 8 pt inside
/// the window, then inside the screen, on whole points as a window stands. Screen points, y up.
public struct TooltipPlacement: Equatable, Sendable {
    /// Where the chip stands from its control on screen.
    public enum Side: Sendable {
        case below, above, right, left
    }

    /// The chip is kept this far inside the window.
    public static let windowInset = Look.Space.s

    public let frame: CGRect
    public let side: Side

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
            frame = CGRect(x: clamp(x, Double(screen.minX), Double(screen.maxX) - width).rounded(), y: up(Double(anchor.midY) - height / 2).rounded(), width: width, height: height)
            side = rightToLeft ? .left : .right
            return
        }
        let below = Double(anchor.minY) - gap - height
        side = below >= max(Double(inside.minY), Double(screen.minY)) ? .below : .above
        let y = clamp(side == .below ? below : Double(anchor.maxY) + gap, Double(screen.minY), Double(screen.maxY) - height)
        frame = CGRect(x: across(Double(anchor.midX) - width / 2).rounded(), y: y.rounded(), width: width, height: height)
    }
}

/// The conversation's paints that are a token in a role of its own: a card that needs the person
/// on the strong line and no ring, a failed card a neutral well under the line that says so in
/// danger words, a card's foot and a harness's chip in the well, and a link's underline in `line-3`.
public enum ConversationPaint {
    /// A card that needs the person: the full strong line, the design's approval card.
    public static func needsEdge(_ look: Look) -> Tint {
        look.separatorStrong
    }

    /// No ring round a card that needs the person: its edge says it, and nothing is drawn round it.
    public static func needsRing(_ look: Look) -> Tint {
        Tint(look.ink, alpha: 0)
    }

    /// A failed card: the neutral well; its words say it failed, in the danger colour.
    public static func failedFill(_ look: Look) -> Tint {
        look.fillWell
    }

    /// A failed card keeps the card's own line.
    public static func failedEdge(_ look: Look) -> Tint {
        look.separator
    }

    /// A card's foot, under its buttons: the well.
    public static func foot(_ look: Look) -> Tint {
        look.fillWell
    }

    /// A harness's chip over an empty chat: the well under the line.
    public static func chipFill(_ look: Look) -> Tint {
        look.fillWell
    }

    public static func chipEdge(_ look: Look) -> Tint {
        look.separator
    }

    /// A link's 1 pt underline under its words in ink: `line-3`, the link's own blue being retired.
    public static func linkUnderline(_ look: Look) -> Tint {
        look.separatorDashed
    }
}
