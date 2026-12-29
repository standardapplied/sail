import SailVT

/// A small mark drawn in ink: its fill (none, on paper and ink), the ink of its letter or icon, and
/// its outline. The marks that may turn over to ink (the rail's chosen item, the chosen project's
/// well, a person's initial) are each one such token, so turning them over is a change of values.
public struct InkMark: Equatable, Sendable {
    public let fill: Tint?
    public let ink: Tint
    public let edge: Tint?

    public init(fill: Tint?, ink: Tint, edge: Tint?) {
        self.fill = fill
        self.ink = ink
        self.edge = edge
    }
}

/// A colour token: an sRGB colour and its opacity over whatever it is drawn on.
public struct Tint: Hashable, Sendable {
    public let rgb: RGB
    public let alpha: Double

    public init(_ hex: UInt32, alpha: Double = 1) {
        self.init(RGB(hex), alpha: alpha)
    }

    public init(_ rgb: RGB, alpha: Double = 1) {
        self.rgb = rgb
        self.alpha = alpha
    }
}

/// The Sail look's tokens, light and dark (`sail-plan/DESIGN-SYSTEM.md`, section 3): cool paper grounds and warm ink. The chrome
/// (the band and the rail) is the ground the card sits on; in the card the side panel is the panel's ground, the page is the main
/// ground, and what floats is raised. Text is ink in three strengths; lines, wells and the row states are the same ink at a
/// strength. One accent, flare, marks what needs you and nothing else (section 3.2); every primary action and the focus
/// are ink; one alarm, the danger crimson, says wrong, overdue or destroys. A primary button, Send, a tooltip, a
/// toast, the company's tile and a checked box are turned over to ink (`inverse`). A link is ink with a `separatorDashed` underline. A state is a glyph
/// and a word in ink, never a hue. A token keeps the app's name; the design's is in its note.
public struct Look: Equatable, Sendable {
    /// The dark appearance, the window's and its terminal's.
    public let isDark: Bool
    /// The terminal's colours, following the look (``Palette``).
    public private(set) var palette: Palette
    /// The design's `chrome`: the window's band and the rail, one ground with no line, the card's ground.
    public let chrome: RGB
    /// The design's `panel`: the side panel.
    public let panel: RGB
    /// The design's `main`: the page and the drawers beside it.
    public let surface: RGB
    /// The design's `raised`: what floats, a menu, a popover, a sheet, the jump field's list.
    public let surfacePop: RGB
    /// The design's `field`: under what is typed in, the composer and a secondary button.
    public let field: Tint
    /// The design's `ink`, `ink-2` and `ink-3`: what is read, its detail and icons at rest, counts, times and heads.
    public let text: Tint
    public let textSecondary: Tint
    public private(set) var textTertiary: Tint
    /// The design's `line`: every divider and a card's edge.
    public private(set) var separator: Tint
    /// The design's `line-2`: the edge of a control and of what floats.
    public private(set) var separatorStrong: Tint
    /// The design's `line-3`: a dashed edge, a hovered control's edge, a divider under the pointer.
    public private(set) var separatorDashed: Tint
    /// The design's `pressed`: under a control while it is pressed, and never at rest.
    public let fillPressed: Tint
    /// The design's `selected`: under a chosen thing or where you are, a menu's highlight, an icon button that is on.
    public let fillChosen: Tint
    /// The design's `hover`: under a control or a row while the pointer is over it.
    public let fillHover: Tint
    /// The design's `well`: a callout, an agent's message, a code block, the shapes drawn while something loads.
    public let fillWell: Tint
    /// The design's `well-2`: a well inside a well, a disabled primary's fill, an initial's disc.
    public let fillWellStrong: Tint
    /// The design's `selection`: under selected text, the ink at a strength, never a colour.
    public let textSelection: Tint
    /// The design's `accent`, flare: the needs-you glyph, the Inbox's badge and the folded channel's dot, and the short line of
    /// Sail's own mark at rest, and nothing else (section 3.2). Never an action's fill nor the focus: those are ink.
    public let accent: RGB
    /// The design's `on-accent`: the digits on a needs-you badge.
    public let onAccent: RGB
    /// The design's `danger`, crimson: wrong, refused, overdue, destroys.
    public let error: RGB
    /// The design's `danger-hover`, `danger-pressed` and `on-danger`: the destructive primary button alone.
    public let errorHover: RGB
    public let errorPressed: RGB
    public let onError: RGB
    /// The design's `on-inverse`: words and marks on `inverse`.
    public let onInverse: RGB
    /// What every neutral strength is made of: the lines, the wells and the row states.
    public let ink: RGB
    /// A line added and a line taken away, inside a diff and nowhere else.
    public let diffAdd: Tint
    public let diffDel: Tint
    /// This look is under Increase Contrast (``contrasted()``).
    public private(set) var increasedContrast = false

    public static let light = Look(
        isDark: false, palette: .light, chrome: RGB(0xEAEDEF), panel: RGB(0xF8FAFC), surface: RGB(0xFFFFFF), surfacePop: RGB(0xFFFFFF), field: Tint(0xFFFFFF),
        text: Tint(0x0E1217), textSecondary: Tint(0x4E5359), textTertiary: Tint(0x62676C),
        separator: Tint(0x0E1217, alpha: 0.09), separatorStrong: Tint(0x0E1217, alpha: 0.15), separatorDashed: Tint(0x0E1217, alpha: 0.30),
        fillPressed: Tint(0x0E1217, alpha: 0.13), fillChosen: Tint(0x0E1217, alpha: 0.075), fillHover: Tint(0x0E1217, alpha: 0.045),
        fillWell: Tint(0x0E1217, alpha: 0.04), fillWellStrong: Tint(0x0E1217, alpha: 0.08), textSelection: Tint(0x0E1217, alpha: 0.15),
        accent: RGB(0xD73626), onAccent: RGB(0xFFFFFF),
        error: RGB(0xB21F41), errorHover: RGB(0xA11738), errorPressed: RGB(0x900D30), onError: RGB(0xFFFFFF),
        onInverse: RGB(0xF6F1E9), ink: RGB(0x0E1217),
        diffAdd: Tint(0x0A7E3A, alpha: 0.10), diffDel: Tint(0xB21F41, alpha: 0.10)
    )

    /// Flare at its full strength, the website's `--sail-flare`, the same on a light ground and a dark one: for a mark that carries no
    /// words (the short line of Sail's own mark, still or drawing itself). Words and badges in flare use ``accent``, which is the
    /// deeper step on a light ground so they stay readable (owner, 27 Dec).
    public static let flare = RGB(0xFC4926)

    public static let dark = Look(
        isDark: true, palette: .dark, chrome: RGB(0x0A0E11), panel: RGB(0x101419), surface: RGB(0x151A1F), surfacePop: RGB(0x1D2227), field: Tint(0xF6F1E9, alpha: 0.03),
        text: Tint(0xF6F1E9), textSecondary: Tint(0xF6F1E9, alpha: 0.72), textTertiary: Tint(0xF6F1E9, alpha: 0.58),
        separator: Tint(0xF6F1E9, alpha: 0.08), separatorStrong: Tint(0xF6F1E9, alpha: 0.14), separatorDashed: Tint(0xF6F1E9, alpha: 0.32),
        fillPressed: Tint(0xF6F1E9, alpha: 0.14), fillChosen: Tint(0xF6F1E9, alpha: 0.09), fillHover: Tint(0xF6F1E9, alpha: 0.05),
        fillWell: Tint(0xF6F1E9, alpha: 0.04), fillWellStrong: Tint(0xF6F1E9, alpha: 0.09), textSelection: Tint(0xF6F1E9, alpha: 0.20),
        accent: RGB(0xFC4926), onAccent: RGB(0x0A0E11),
        error: RGB(0xEA808A), errorHover: RGB(0xF39098), errorPressed: RGB(0xD9717B), onError: RGB(0x0A0E11),
        onInverse: RGB(0x0E1217), ink: RGB(0xF6F1E9),
        diffAdd: Tint(0x5BBD74, alpha: 0.16), diffDel: Tint(0xEA808A, alpha: 0.16)
    )

    /// The design's `focus`: the ink, the 2 pt ring round a control and the 1 pt edge of a field holding the keys (owner, 24 Dec:
    /// flare is left to what needs you). A refused field's edge is the danger, so the two are told apart by hue as well as by halo.
    public var focus: Tint {
        Tint(ink)
    }

    /// The 2 pt halo outside a field holding the keys: the ink at a fifth.
    public var focusSoft: Tint {
        Tint(ink, alpha: Self.halo)
    }

    /// The 2 pt halo outside a refused field holding the keys: the danger at a fifth.
    public var errorSoft: Tint {
        Tint(error, alpha: Self.halo)
    }

    /// How strongly a field's halo is drawn: a fifth.
    public static let halo = 0.2

    /// The page's ground: the design's `main`, the same as `surface`.
    public var canvas: RGB {
        surface
    }

    /// Between rows of data: the line itself, as the design has one.
    public var gridLine: Tint {
        separator
    }

    /// The design's `terminal`: the ground a terminal is drawn on, white in the light look and obsidian in the dark.
    public var terminal: RGB {
        palette.background
    }

    /// Under selected text in a view without the keys or a window in the back: the same tint at half
    /// the strength, as the system quietens its own.
    public var textSelectionQuiet: Tint {
        Tint(textSelection.rgb, alpha: textSelection.alpha / 2)
    }

    /// The design's `inverse`, what is turned over to ink: every primary button and Send, a tooltip, a toast, the company's tile, a
    /// checked box. The text's own ink as a ground.
    public var inverse: RGB {
        text.rgb
    }

    /// The design's `inverse-hover` and `inverse-pressed`: the primary's fill under the pointer and pressed, and nothing else.
    /// The ink steps toward `ink-2`, half the way under the pointer and the whole way pressed, so `on-inverse` reads on each in both
    /// looks; the iPhone's card buttons, which have no pointer, take the pressed step.
    public var inverseHover: Tint {
        Tint(text.rgb.blended(toward: textSecondary.rgb, by: 0.5), alpha: (text.alpha + textSecondary.alpha) / 2)
    }

    public var inversePressed: Tint {
        textSecondary
    }

    /// The look a thing turned over to ink is drawn in: the other look, its grounds this one's
    /// `inverse` and its ink this one's `onInverse`, under Increase Contrast when this one is. A
    /// toast's words and controls take it.
    public var turnedOver: Look {
        let other = isDark ? Look.light : Look.dark
        return increasedContrast ? other.contrasted() : other
    }

    /// The user menu's chosen Appearance: turned over to ink.
    public var menuHighlight: InkMark {
        InkMark(fill: Tint(inverse), ink: Tint(onInverse), edge: nil)
    }

    /// The user menu's avatar disc: turned over to ink.
    public var menuAvatar: InkMark {
        InkMark(fill: Tint(inverse), ink: Tint(onInverse), edge: nil)
    }

    /// The rail's user button while its menu is open: outlined in the secondary ink.
    public var railOpen: InkMark {
        InkMark(fill: nil, ink: text, edge: textSecondary)
    }

    /// A project's letter well: an outline in the strong hairline, its letter quiet.
    public var well: InkMark {
        InkMark(fill: nil, ink: textSecondary, edge: separatorStrong)
    }

    /// The card's edge on the chrome, along its top and down its leading side: the line in both looks.
    /// Nil would draw none.
    public var cardEdge: Tint? {
        separator
    }

    /// The chosen project's letter well: outlined, and lettered, in full ink.
    public var wellChosen: InkMark {
        InkMark(fill: nil, ink: text, edge: text)
    }

    /// The kit's avatar (DESIGN-SYSTEM.md section 5, Avatar): initials on the strong well in the secondary ink, no ring.
    public var avatarInitials: InkMark {
        InkMark(fill: fillWellStrong, ink: textSecondary, edge: nil)
    }

    /// A person's initial beside their handle: an outline in the strong hairline, the letter in ink.
    public var avatar: InkMark {
        InkMark(fill: nil, ink: text, edge: separatorStrong)
    }

    /// The Account view's header disc (the page's `.av`): the one initial on the hover fill under a
    /// hairline ring.
    public var headerAvatar: InkMark {
        InkMark(fill: fillHover, ink: text, edge: separator)
    }

    /// This look under Increase Contrast: lines and edges stronger, tertiary text as strong as
    /// secondary. The focus ring is opaque already, and the terminal's inks are each 4.5:1 on its ground already.
    public func contrasted() -> Look {
        var look = self
        look.separator = Tint(separator.rgb, alpha: isDark ? 0.32 : 0.30)
        look.separatorStrong = Tint(separatorStrong.rgb, alpha: isDark ? 0.50 : 0.45)
        look.separatorDashed = look.separatorStrong
        look.textTertiary = textSecondary
        look.increasedContrast = true
        return look
    }

    /// How strongly what is disabled, stale, pending or dragged is drawn: one strength for all.
    public static let dim = 0.45
    /// How strongly ink covers a pane that cannot take input.
    public static let scrim = 0.3
    /// How strongly a terminal's own ground washes its last screen while it reconnects.
    public static let reconnectDim = 0.4
    /// How faint a loader's breathing cursor grows at the low of its breath.
    public static let breath = 0.35

    /// How strongly a split's terminals without the focus are washed with their own ground, light look and dark (DESIGN-SYSTEM.md
    /// section 3.3, `split-wash`): the focused one is the one left clear.
    public static let splitWash = (light: 0.20, dark: 0.25)

    /// The wash over a split's terminal without the focus: the terminal's own ground at ``splitWash``'s strength.
    public var splitWash: Tint {
        Tint(terminal, alpha: isDark ? Look.splitWash.dark : Look.splitWash.light)
    }

    /// The ink laid over a pane that cannot take input until something over it is done: the ink of
    /// this look's shadows, so the pane falls back in both looks.
    public var scrim: Tint {
        Tint(isDark ? RGB(0x000000) : text.rgb, alpha: Look.scrim)
    }

    /// The one family every rounded corner of the app comes from, by what it rounds, so things of a
    /// kind round alike wherever they sit: 7 for what is pressed or chosen, 10 for what floats, 12 for
    /// a box on a page, 14 for the chat box, 4 only for a mark inside a line of text. Windows, sheets,
    /// menus and system controls keep the platform's own.
    public enum Corner {
        /// A mark inside a line of text: a keycap, a check box, inline code, a skeleton bar.
        public static let mark = 4.0
        /// What is pressed, typed in or chosen, and its tile: a button (a row's ⋯, a tab's close,
        /// Send in the chat box), a field, a segment and its thumb, a row's tile, a chip, a letter
        /// tile, a tooltip, a tab and the pane it joins.
        public static let control = 7.0
        /// What floats over a page: a popover, a picker, a menu, the jump field's list, a toast; and the top-leading corner of the
        /// card the window's work sits in on the chrome.
        public static let panel = 10.0
        /// The segmented control's thumb, inset 2 pt in its track's 7.
        public static let thumb = 5.0
        /// The company's tile at the top of the rail, as the shell's ruling draws it (DESIGN-SYSTEM.md section 4).
        public static let tile = 8.0
        /// A box in a page: a card, a banner, a code block, a list's frame, a detail box, an empty
        /// state's tile, an agent's message, a chat card, an ask's card and a card on a board.
        public static let box = 12.0
        /// The chat box, the one floating card a page is written in.
        public static let chatBox = 14.0
        /// A card of rows on the iPhone (its drawer, Settings, Account), continuous: half its row less a hair, so a card of one row still
        /// reads as a card and not a pill (DESIGN-SYSTEM.md, "Cards on the iPhone").
        public static let touchCard = 24.0
        /// A state mark under 12 pt, where a mark's own corner would make a disc of it; it goes with
        /// the state mark, which the state glyphs are replacing.
        public static let stateMark = mark / 2
        /// How near a rounder box's edge what stands in it follows the box's corner instead of its own.
        public static let reach = 8.0

        /// A disc or a capsule whose short side is `side`.
        public static func full(_ side: Double) -> Double {
            side / 2
        }

        /// The corner of what stands `inset` inside the edge of a box rounded at `outer` (a face inside
        /// its hairline, a thumbnail in its chip): within `reach` the box's corner less the inset, and
        /// never less than its `own` step. A ring drawn round a box is the other way: the box's corner
        /// and the ring's reach.
        public static func inside(_ outer: Double, inset: Double, own: Double = control) -> Double {
            inset <= reach ? max(own, outer - inset) : own
        }
    }
    /// The room every control keeps around its box: a button's focus halo draws in it, so no bounds
    /// of its own clip it; a field, which has no halo, keeps the same, so layouts frame every
    /// control alike.
    public static let controlRoom = 4.0
    /// The disc a person's initial stands on where it opens their account: the user menu's.
    public static let avatarSide = 32.0
    /// The widest a column of words or a list is read comfortably.
    public static let readableWidth = 480.0
    /// The edge every bordered control has, transparent or not: its padding is measured inside it,
    /// as the design's `border-box` measures it.
    public static let hairline = 1.0

    /// Layout spacing, the 4-point scale and nothing else (clients/DESIGN.md), each step by what it
    /// is for.
    public enum Space {
        /// Inside a cluster: an icon to its label, a mark to its word.
        public static let xs = 4.0
        /// Between controls that belong together; a row's inner gap; a small box's padding.
        public static let s = 8.0
        /// A card's or a banner's padding; a label group to its control.
        public static let m = 12.0
        /// A panel's, a popover's or a footer's padding; between cards in a column.
        public static let l = 16.0
        /// A list row's leading inset on a page.
        public static let xl = 20.0
        /// A sheet's padding; between sections of a page.
        public static let xxl = 24.0
        /// A page's side margins.
        public static let x3l = 32.0

        /// Every step under the name the design gives it, smallest first.
        public static let named: [(name: String, value: Double)] = [
            ("space-xs", xs), ("space-s", s), ("space-m", m), ("space-l", l), ("space-xl", xl), ("space-xxl", xxl), ("space-x3l", x3l),
        ]
    }

    /// The heights the components own (clients/DESIGN.md): a screen never sets one of its own.
    public enum Size {
        /// A control inside a list row or a line of text.
        public static let controlRow = 20.0
        /// Buttons and fields in bars, panels and rows of controls.
        public static let controlSmall = 28.0
        /// Buttons and fields in forms and page heads: the default.
        public static let controlRegular = 32.0
        /// Welcome and sign-in only.
        public static let controlLarge = 36.0
        /// A row of the files tree.
        public static let rowTree = 24.0
        /// A row of the side panel, a picker, a menu.
        public static let rowSide = 28.0
        /// A row with a name and a detail line.
        public static let rowTwoLine = 52.0
        /// A header bar over a panel or pane.
        public static let bar = 44.0
        /// The status strip over a tab's foot.
        public static let strip = 32.0
        /// A letter or icon tile in a one-line row.
        public static let tileS = 20.0
        /// A letter or icon tile in a two-line row.
        public static let tileM = 28.0
        /// The window's band, the rail's width and the main surface's header row (DESIGN-SYSTEM.md section 3.5).
        public static let band = 40.0, rail = 52.0
        /// A tile on the rail (the company's, a destination's) and the account's avatar at its foot.
        public static let railTile = 32.0, avatar = 28.0
        /// A section head in a side panel, a menu's section head, and a menu's separator with the 4 pt over and under it.
        public static let head = 28.0, menuHead = 24.0, menuSeparator = 9.0
        /// The main surface's one-line list row.
        public static let rowLine = 32.0
        /// The iPhone's card rows (DESIGN-SYSTEM.md, "Cards on the iPhone"), beside the design's table and not in it: the box a row's
        /// glyph stands in, and the avatar that leads a row in its place; a row of one line of words and no glyph; the person's avatar
        /// at the head of their Account page; and the gap between a row's title and its quiet second line.
        public static let touchGlyphBox = 24.0, touchRowAvatar = 24.0, touchLine = 48.0, touchHeroAvatar = 80.0, touchLineGap = 2.0

        /// Every size under the name the design gives it.
        public static let named: [(name: String, value: Double)] = [
            ("control-row", controlRow), ("control-small", controlSmall), ("control-regular", controlRegular), ("control-large", controlLarge),
            ("row-tree", rowTree), ("row-side", rowSide), ("row-two-line", rowTwoLine), ("bar", bar), ("strip", strip),
            ("tile-s", tileS), ("tile-m", tileM), ("band", band), ("rail", rail), ("rail-tile", railTile), ("avatar", avatar), ("head", head),
            ("menu-head", menuHead), ("menu-separator", menuSeparator), ("row-line", rowLine),
        ]
    }

    /// Durations, in seconds, each by what it times (DESIGN-SYSTEM.md section 3.6). Hover, press and focus appear at once and
    /// leave over `fade`; what moves into place takes the mechanical curve (``Look/Ease``), and an exit a short linear fade.
    public enum Timing {
        /// A hover's fill, a press and a focus ring leaving; a row inserted or removed, fading.
        public static let fade = 0.12
        /// A tab's underline and a segmented thumb sliding to the new choice; a pane sliding in or out.
        public static let slide = 0.18
        /// A row's hover actions leaving.
        public static let actionsOut = 0.08
        /// A tooltip coming and going.
        public static let tooltipIn = 0.1, tooltipOut = 0.06
        /// A menu or popover opening and closing.
        public static let menuIn = 0.12, menuOut = 0.08
        /// A submenu: the pointer rests this long on its row before it opens, then it comes in over `submenuIn`.
        public static let submenuDelay = 0.15, submenuIn = 0.1
        /// A section folding, and its chevron turning.
        public static let fold = 0.16, chevron = 0.12
        /// The side panel hiding or showing, a sheet and its scrim, Jump to latest.
        public static let panel = 0.2
        /// A drawer opening, and Files coming beside a terminal.
        public static let drawer = 0.22
        /// What leaves takes about two thirds of its way in, each beside its enter: a file pane closing (`slide` in), the side panel
        /// hiding (`panel` in), a sheet and its scrim going (`panel` in), a drawer or Files beside a terminal closing (`drawer` in).
        public static let baseOut = 0.14, paneOut = 0.16, sheetOut = 0.14, drawerOut = 0.16
        /// A toast coming and going.
        public static let toastIn = 0.18, toastOut = 0.12
        /// How long typed letters gather into one jump in a menu.
        public static let typeAhead = 1.0
        /// A spinner's turn.
        public static let turn = 0.7
        /// A working state glyph's turn: slower than a spinner's, as it says a state, not a wait.
        public static let glyphTurn = 2.4
        /// A pulse, there and back; `stagger` between one pulsing dot and the next.
        public static let pulse = 1.2, stagger = 0.2
        /// A row's progress line growing along its foot.
        public static let progress = 3.0
        /// How long every wait shows nothing, a skeleton or a control's spinner, so a fast answer never flashes one.
        public static let skeletonDelay = 0.15
        /// How long a loader waits before it adds one line saying what it waits on.
        public static let slowSaid = 3.0
        /// The brand mark's cycle, drawn by `drawn` of it and held whole until `held` (Mast's
        /// `loading-draw`).
        public static let draw = 1.8, drawn = 0.45, held = 0.7
        /// How long the pointer rests before a tooltip shows, and how long after one goes the next
        /// shows at once.
        public static let tooltipDelay = 0.4, tooltipWarm = 1.0
        /// How long a word said after an act holds: "Copied".
        public static let said = 1.5
        /// How long "Updated" holds over a file that changed underneath, and its changed lines' bars.
        public static let updated = 3.0, changed = 10.0
        /// How long a sentence that needs nothing from the person stays before it goes by itself.
        public static let told = 10.0
        /// How long a pane that is ending waits before it says so, so a quick end says nothing.
        public static let endingSaid = 0.2
        /// How long a terminal attaching for the first time waits, its replay drawn, for the redraw it asked its program for by
        /// taking the keyboard, before it shows its screen anyway; and how long with no output after attaching it shows it
        /// whatever it heard.
        public static let redraw = 0.3, firstShown = 2.0
        /// How long a workbench waits before it keeps where its panes stand, so a drag keeps once.
        public static let keep = 0.3
        /// How often a running count is read again: a second's, a stale list's ages, a terminal's
        /// latency.
        public static let second = 1.0, ages = 15.0, latency = 0.5
        /// How far past its moment a timer wakes, so what it waited for has come.
        public static let past = 0.01
        /// How long a drag rests over a shut folder before it opens, as Finder's.
        public static let springLoad = 0.7
        /// How long a drop runs before a toast says so, so a quick one never flashes it, and how
        /// long a toast says a result: two lines to read, longer than a word `said`.
        public static let dropQuiet = 0.3, toastStays = 4.0
        /// One frame of a 60 Hz display: how often a layout still settling is read again.
        public static let frame = 1.0 / 60
        /// Half a blink of an insertion point, as the system's: shown this long, hidden this long.
        public static let blink = 0.5
        /// How long typing rests before what was typed is sent to be found, so a word is asked for once.
        public static let typingPause = 0.25
        /// How often what is said in minutes is said again: "5m ago" in a list that stands open.
        public static let minute = 60.0
        /// The least time between two of a terminal's bells that are felt: a program ringing over and over is felt once in it.
        public static let bellRest = 1.0
    }

    /// A pane's way in and its way out (DESIGN-SYSTEM.md section 3.6, "Panels: lay out once, then move"): how long each takes, and how
    /// far it travels, each by the pane that moves. Every pane is laid out once at its final place and moved there by a transform.
    public struct Pane: Equatable, Sendable {
        /// How long it takes coming and going.
        public let enter: Double, exit: Double
        /// How far it travels coming and going, in points toward its own side; nil where it travels its own width.
        public let travelIn: Double?, travelOut: Double?
        /// Whether it fades coming and going; one that does not fades only where motion is reduced, in place of its slide.
        public let fadesIn: Bool, fadesOut: Bool

        /// The side panel (`⌘\`): its own width from under the card's edge, no fade, `paneIn` and `paneOut`.
        public static let sidePanel = Pane(enter: Timing.panel, exit: Timing.paneOut, travelIn: nil, travelOut: nil, fadesIn: false, fadesOut: false)
        /// A thread's drawer, and Files beside a terminal: 16 pt and a fade in, 8 pt and a linear fade out, `drawer` and `drawerOut`.
        public static let drawer = Pane(enter: Timing.drawer, exit: Timing.drawerOut, travelIn: 16, travelOut: 8, fadesIn: true, fadesOut: true)
        /// A file opened from the tree: its own width from the tree's side and back, clipped to its place, `base` and `baseOut`.
        public static let file = Pane(enter: Timing.slide, exit: Timing.baseOut, travelIn: nil, travelOut: nil, fadesIn: false, fadesOut: false)
        /// A sheet's scrim: a fade in over `sheetIn`, a linear fade out over `sheetOut`, never moving.
        public static let sheet = Pane(enter: Timing.panel, exit: Timing.sheetOut, travelIn: 0, travelOut: 0, fadesIn: true, fadesOut: true)
    }

    /// The curves: the one everything that moves into place takes, the site's `--ease-mechanical`: `cubic-bezier(0.16, 1, 0.3, 1)`;
    /// and a loop's.
    public enum Ease {
        public static let mechanical = (x1: 0.16, y1: 1.0, x2: 0.3, y2: 1.0)
        /// The curve of a loop and nothing else: a skeleton's pulse, a cursor's breath, `cubic-bezier(0.45, 0, 0.55, 1)`.
        public static let breathe = (x1: 0.45, y1: 0.0, x2: 0.55, y2: 1.0)
        /// How far a menu or popover grows from as it opens, and how far a tooltip and a toast travel coming in.
        public static let menuScale = 0.97, tooltipTravel = 2.0, toastRise = 8.0
    }

    /// The two depths a thing floating over the window takes, each a stack of soft layers in the ink,
    /// deeper in the dark look, where a light one would not show. Only what floats casts one; a card,
    /// a pane or anything else in the flow of a page stays flat, on a hairline.
    public enum Shadow: Equatable, Sendable, CaseIterable {
        /// Lifted a little off the page: the chat box, a tooltip, Jump to Latest.
        case raised
        /// Floating over the content: a popover, a picker, a panel slid over it.
        case floating

        public struct Layer: Equatable, Sendable {
            public let y: Double, blur: Double, spread: Double, color: Tint

            public init(y: Double, blur: Double, spread: Double = 0, color: Tint) {
                self.y = y
                self.blur = blur
                self.spread = spread
                self.color = color
            }
        }

        public func layers(_ look: Look) -> [Layer] {
            switch (self, look.isDark) {
            case (.raised, false): [Layer(y: 6, blur: 18, color: Tint(0x0E1217, alpha: 0.14)), Layer(y: 1, blur: 2, color: Tint(0x0E1217, alpha: 0.10))]
            case (.raised, true): [Layer(y: 8, blur: 22, color: Tint(0x000000, alpha: 0.55)), Layer(y: 1, blur: 2, color: Tint(0x000000, alpha: 0.5))]
            case (.floating, false): [Layer(y: 0, blur: 0, spread: 0.5, color: Tint(0x0E1217, alpha: 0.05)), Layer(y: 4, blur: 10, color: Tint(0x0E1217, alpha: 0.07)), Layer(y: 14, blur: 36, color: Tint(0x0E1217, alpha: 0.14))]
            case (.floating, true): [Layer(y: 0, blur: 0, spread: 1, color: Tint(0x000000, alpha: 0.5)), Layer(y: 6, blur: 14, color: Tint(0x000000, alpha: 0.35)), Layer(y: 18, blur: 44, color: Tint(0x000000, alpha: 0.5))]
            }
        }

        /// How far past its box the shadow reaches on its longest side in the deeper look: the room
        /// a box in a window of its own keeps around it, so the window's edge never cuts the shadow.
        public var reach: Double {
            [Look.light, .dark].flatMap(layers).map { abs($0.y) + $0.blur + $0.spread }.max() ?? 0
        }
    }
}
