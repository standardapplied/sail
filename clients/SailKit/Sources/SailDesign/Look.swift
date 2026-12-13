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

/// The Sail look's tokens, dark and light (`design-language.md` 2.1.1, and the controls spec's
/// table). The accent is terracotta always, never the system's. Text on it is `onAccent`: dark ink
/// in the dark appearance, white in the light (the owner's choice), which is 3.43:1 on terracotta,
/// so text on an accent fill is always large text (bold) and counts against 3:1. Status colours are
/// Mast's; terracotta never means a status or an error. Inside the card the look is paper and
/// ink, as the website's, on a neutral grey chrome made of that same ink: nothing is filled at rest
/// but the one primary action; structure is hairlines and mono
/// eyebrows; a chosen thing is full-weight ink on the neutral chosen tile. Terracotta marks only where
/// input goes (the caret, the cursor with the keys, focus, a link's underline) and the primary
/// action, never where you are or what is chosen (a checked control's own mark aside), and red
/// (crimson) means wrong or destroys. The accent's tint is only under selected text and in the
/// focus halo.
public struct Look: Equatable, Sendable {
    /// The terminal's colours, its selection and idle cursor taken from this look's tokens.
    public private(set) var palette: Palette
    public let canvas: RGB
    public let surface: RGB
    public let surfacePop: RGB
    public let text: Tint
    public let textSecondary: Tint
    public private(set) var textTertiary: Tint
    public private(set) var separator: Tint
    public private(set) var separatorStrong: Tint
    public private(set) var gridLine: Tint
    public let accent: RGB
    public let accentHover: RGB
    public let accentPressed: RGB
    public let onAccent: RGB
    /// Under a control while it is pressed, and never at rest: stronger than `fillChosen`, so
    /// pressing a chosen row shows.
    public let fillPressed: Tint
    /// Under a chosen thing or where you are (the rail's item, a list's row, a question's answer, the
    /// line a ⌘-click went to): a step over hover and a step under pressed on every ground it
    /// stands on; neutral, as the accent marks where input goes and the primary action, never what
    /// is chosen.
    public let fillChosen: Tint
    /// Under a control or a row while the pointer is over it, and the placeholder shapes drawn
    /// while something loads: Mast's `--surface-hover`.
    public let fillHover: Tint
    public private(set) var focusHalo: Tint
    /// Under selected text in every text view, field and the terminal, which draw it in `text`:
    /// the accent's one tint besides the halo, never the system's blue. 14.5:1 in light, 10.9:1 in
    /// dark, over the surface.
    public let textSelection: Tint
    public let error: RGB
    public let errorHover: RGB
    public let errorPressed: RGB
    public let onError: RGB
    public let warning: RGB
    public let success: RGB
    public let info: RGB
    public let ink: RGB
    public let onInk: RGB

    public static let dark = Look(
        palette: .dark, canvas: RGB(0x0A0E11), surface: RGB(0x12171B), surfacePop: RGB(0x161C21), text: Tint(0xF6F1E9),
        textSecondary: Tint(0xF6F1E9, alpha: 0.78), textTertiary: Tint(0xF6F1E9, alpha: 0.55), separator: Tint(0xF6F1E9, alpha: 0.14),
        separatorStrong: Tint(0xF6F1E9, alpha: 0.24), gridLine: Tint(0xF6F1E9, alpha: 0.07), accent: RGB(0xFC4926), accentHover: RGB(0xFF7350),
        accentPressed: RGB(0xE23E1D), onAccent: RGB(0x0A0E11),
        fillPressed: Tint(0xF6F1E9, alpha: 0.12), fillChosen: Tint(0xF6F1E9, alpha: 0.07), fillHover: Tint(0xF6F1E9, alpha: 0.04), focusHalo: Tint(0xFC4926, alpha: 0.55), textSelection: Tint(0xFC4926, alpha: 0.30), error: RGB(0xF2788D), errorHover: RGB(0xD06779),
        errorPressed: RGB(0xB35968), onError: RGB(0x0A0E11),
        warning: RGB(0xD08FA6), success: RGB(0x86B89A), info: RGB(0x7FBFCA), ink: RGB(0xF6F1E9), onInk: RGB(0x0A0E11)
    ).withTerminalInk()

    public static let light = Look(
        palette: .light, canvas: RGB(0xF8FAFC), surface: RGB(0xFDFFFF), surfacePop: RGB(0xFFFFFF), text: Tint(0x0E1217),
        textSecondary: Tint(0x383E43), textTertiary: Tint(0x6D7277), separator: Tint(0x0E1217, alpha: 0.12), separatorStrong: Tint(0x0E1217, alpha: 0.22),
        gridLine: Tint(0x0E1217, alpha: 0.06), accent: RGB(0xFC4926), accentHover: RGB(0xD73626), accentPressed: RGB(0xB92C1E),
        onAccent: RGB(0xFFFFFF),
        fillPressed: Tint(0x0E1217, alpha: 0.12), fillChosen: Tint(0x0E1217, alpha: 0.07), fillHover: Tint(0x0E1217, alpha: 0.04), focusHalo: Tint(0xFC4926, alpha: 0.42),
        textSelection: Tint(0xFC4926, alpha: 0.20), error: RGB(0xB91C3C), errorHover: RGB(0x9F1834), errorPressed: RGB(0x89152C), onError: RGB(0xFFFFFF), warning: RGB(0x9D4260), success: RGB(0x256E4A),
        info: RGB(0x17646F), ink: RGB(0x0E1217), onInk: RGB(0xF8FAFC)
    ).withTerminalInk()

    /// The window's ground around the card (the title band, the tab strip and the rail): the look's
    /// own ink laid over its canvas, so it is the theme's grey and never a colour of its own.
    public var chrome: RGB {
        canvas.blended(toward: text.rgb, by: chromeInk)
    }

    /// The chrome one step off, under the tab strip's count: the same ink at twice the strength.
    public var chromeWash: RGB {
        canvas.blended(toward: text.rgb, by: 2 * chromeInk)
    }

    /// How much of its ink the chrome lays over the canvas: in light as little as keeps the card a
    /// step off it (1.08:1, the owner's frame of 1 Dec at 1.10:1), so the chrome reads light, not
    /// grey; in dark more, as the paper ink on the near-black canvas needs it to stand off the card.
    public var chromeInk: Double {
        palette.isDark ? 0.07 : 0.04
    }

    /// Under selected text in a view without the keys or a window in the back: the same tint at half
    /// the strength, as the system quietens its own.
    public var textSelectionQuiet: Tint {
        Tint(textSelection.rgb, alpha: textSelection.alpha / 2)
    }

    /// What is turned over to ink: the text's own ink as a ground, and the paper's warm white on it.
    public var inverse: RGB {
        text.rgb
    }

    /// The accent as text and a link's ink (the design's `--accent-t`): deeper in light, lighter in
    /// dark, so it reads on the canvas.
    public var accentText: RGB {
        palette.isDark ? RGB(0xFF7350) : RGB(0xC8321F)
    }

    public var onInverse: RGB {
        palette.isDark ? RGB(0x0E1217) : RGB(0xF6F1E9)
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

    /// The content card's outline on the chrome: none in light, where the ground sets the card off;
    /// a hairline in dark, where the card's panel and the chrome are 1.04:1. Nil draws none, and
    /// nothing lies over the card.
    public var cardEdge: Tint? {
        palette.isDark ? separator : nil
    }

    /// The chosen project's letter well: outlined, and lettered, in full ink.
    public var wellChosen: InkMark {
        InkMark(fill: nil, ink: text, edge: text)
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

    /// This look with its terminal's selection, `textSelection` over the terminal's background under
    /// its own foreground, and its idle cursor, `textTertiary` over that background: both opaque,
    /// fixed colours, so a change of those tokens reaches the terminal too.
    private func withTerminalInk() -> Look {
        var look = self
        let ground = palette.background
        look.palette.selection = SelectionInk(foreground: palette.foreground, background: ground.blended(toward: textSelection.rgb, by: textSelection.alpha))
        look.palette.idleCursor = ground.blended(toward: textTertiary.rgb, by: textTertiary.alpha)
        return look
    }

    /// This look under Increase Contrast: edges and hairlines about twice as strong, tertiary text
    /// as strong as secondary, and an opaque focus halo.
    public func contrasted() -> Look {
        var look = self
        let dark = palette.isDark
        look.separator = Tint(separator.rgb, alpha: dark ? 0.32 : 0.30)
        look.separatorStrong = Tint(separatorStrong.rgb, alpha: dark ? 0.50 : 0.45)
        look.gridLine = Tint(gridLine.rgb, alpha: dark ? 0.16 : 0.15)
        look.textTertiary = textSecondary
        look.focusHalo = Tint(accent)
        return look.withTerminalInk()
    }

    /// How strongly what is disabled, stale, pending or dragged is drawn: one strength for all.
    public static let dim = 0.45
    /// How strongly ink covers a pane that cannot take input.
    public static let scrim = 0.3

    /// The ink laid over a pane that cannot take input until something over it is done: the ink of
    /// this look's shadows, so the pane falls back in both looks.
    public var scrim: Tint {
        Tint(palette.isDark ? RGB(0x000000) : text.rgb, alpha: Look.scrim)
    }

    /// A pane's own `ground` laid over it while another pane has the keys, at the scrim's strength
    /// (Ghostty's unfocused split opacity of 0.7): a click gives it the keys, so its words quieten
    /// and the pane does not darken.
    public static func unfocused(_ ground: RGB) -> Tint {
        Tint(ground, alpha: scrim)
    }

    /// The one family every rounded corner of the app comes from, by what it rounds, so things of a
    /// kind round alike wherever they sit: 6 for what is pressed or chosen, 10 for a box, 4 only for
    /// a mark inside a line of text. Windows, sheets, menus and system controls keep the platform's
    /// own.
    public enum Corner {
        /// A mark inside a line of text: a keycap, a check box, inline code, a skeleton bar.
        public static let mark = 4.0
        /// What is pressed, typed in or chosen, and its tile: a button (a row's ⋯, a tab's close,
        /// Send in the chat box), a field, a segment and its thumb, a row's tile, a chip, a letter
        /// tile, a tooltip, a tab and the pane it joins.
        public static let control = 6.0
        /// A box in or over a page: a banner, a card, a code block, a list's frame, a popover, a
        /// picker, a sheet's content, an empty state's tile, a detail box, the chat box, a person's
        /// message, a chat card and an ask's card.
        public static let panel = 10.0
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
    /// The least side of what a finger taps, on an iPhone or an iPad: a control drawn smaller keeps
    /// its box and takes its touches from this much room.
    public static let touchTarget = 44.0
    /// The disc a person's initial stands on where it opens their account: the user menu's on the
    /// Mac, a bar's on an iPhone or an iPad.
    public static let avatarSide = 32.0
    /// The widest a column of words or a list is read comfortably: an iPad shows an iPhone's layout
    /// at this width.
    public static let readableWidth = 480.0
    /// The edge every bordered control has, transparent or not: its padding is measured inside it,
    /// as the design's `border-box` measures it.
    public static let hairline = 1.0
    /// How far inside the window's edge the content card stands, the chrome showing round it.
    public static let cardMargin = 2.0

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

        /// Every size under the name the design gives it.
        public static let named: [(name: String, value: Double)] = [
            ("control-row", controlRow), ("control-small", controlSmall), ("control-regular", controlRegular), ("control-large", controlLarge),
            ("row-tree", rowTree), ("row-side", rowSide), ("row-two-line", rowTwoLine), ("bar", bar), ("strip", strip),
            ("tile-s", tileS), ("tile-m", tileM),
        ]
    }

    /// Durations, in seconds, each by what it times. Hover and press repaint at once and take none.
    public enum Timing {
        /// A thing fading in or out: a row's actions, a tooltip.
        public static let fade = 0.12
        /// A pane sliding in or out.
        public static let slide = 0.18
        /// A spinner's turn.
        public static let turn = 0.7
        /// A working state glyph's turn: slower than a spinner's, as it says a state, not a wait.
        public static let glyphTurn = 2.4
        /// A pulse, there and back; `stagger` between one pulsing dot and the next.
        public static let pulse = 1.2, stagger = 0.2
        /// A row's progress line growing along its foot.
        public static let progress = 3.0
        /// How long a skeleton waits before it shows, so a fast answer never flashes one.
        public static let skeletonDelay = 0.15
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
    }

    /// The two depths a thing over the page takes, each a stack of soft layers, deeper in the dark
    /// look, where a light one would not show. What lies in the flow of a page stays flat, on a
    /// hairline.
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
            switch (self, look.palette.isDark) {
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
