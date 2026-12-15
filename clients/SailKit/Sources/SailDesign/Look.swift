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

/// The Sail look's tokens, light and dark (`sail-plan/DESIGN-SYSTEM.md`, section 3): monochrome ink
/// on neutral grounds. The chrome (the band and the rail) is the ground the card sits on; in the card the
/// side panel is the panel's grey, the page is the main ground, and what floats is raised. Text is ink in three strengths; lines, wells and
/// the row states are the same ink at a strength. The one colour that means something is the
/// danger red: wrong, overdue or destroys. The primary action, a toast and a tooltip are turned over
/// to ink (`inverse`); a link has its own blue ink, and the keyboard's focus ring its own, and
/// neither is used for anything else. A state is a glyph and a word in ink, never a hue.
public struct Look: Equatable, Sendable {
    /// The dark appearance: the window's, never the terminal's, which is obsidian in both.
    public let isDark: Bool
    /// The terminal's colours, its selection and idle cursor its own inks over its obsidian.
    public private(set) var palette: Palette
    /// The design's `chrome`: the window's band and the rail, one ground with no line, the card's ground.
    public let chrome: RGB
    /// The design's `panel`: the side panel.
    public let panel: RGB
    /// The design's `main`: the page and the drawers beside it.
    public let surface: RGB
    /// The design's `raised`: what floats, a popover, a menu, a sheet, the jump field's list.
    public let surfacePop: RGB
    /// The design's `field`: under what is typed in, the chat box and a secondary button.
    public let field: Tint
    public let text: Tint
    public let textSecondary: Tint
    public private(set) var textTertiary: Tint
    /// The design's `line`: every divider and a card's edge.
    public private(set) var separator: Tint
    /// The design's `line-2`: the edge of a control and of a card that asks something of the person.
    public private(set) var separatorStrong: Tint
    /// The design's `line-3`: a dashed edge, where something is missing or may be dropped.
    public private(set) var separatorDashed: Tint
    /// Under a control while it is pressed, and never at rest: a step over `fillChosen`, so pressing
    /// a chosen row shows. No token of the design's table, which has no pressed state.
    public let fillPressed: Tint
    /// The design's `selected`: under a chosen thing or where you are (the rail's item, a list's row,
    /// a question's answer, the line a ⌘-click went to).
    public let fillChosen: Tint
    /// The design's `hover`: under a control or a row while the pointer is over it.
    public let fillHover: Tint
    /// The design's `well`: a callout, an agent's message, a code block, a checks or approval box, the
    /// shapes drawn while something loads.
    public let fillWell: Tint
    /// The design's `well-2`: a well inside a well, a meter's track.
    public let fillWellStrong: Tint
    /// The design's `focus`, opaque: the ring round a button and the edge of a field that holds the
    /// keys, and nothing else.
    public let focusHalo: Tint
    /// Under selected text in every text view and field, which draw it in `text`: the ink at a
    /// strength, never a colour.
    public let textSelection: Tint
    /// The design's `link`: the words of a link, and nothing else.
    public let link: RGB
    /// The design's `danger`.
    public let error: RGB
    public let errorHover: RGB
    public let errorPressed: RGB
    public let onError: RGB
    /// The primary action's fill under the pointer and pressed: steps of `inverse` toward its ink.
    public let inverseHover: RGB
    public let inversePressed: RGB
    /// The design's `pri-ink`: words and marks on `inverse`.
    public let onInverse: RGB
    /// What every neutral strength is made of: the lines, the wells and the row states.
    public let ink: RGB
    /// A line added and a line taken away, inside a diff and nowhere else.
    public let diffAdd: Tint
    public let diffDel: Tint
    /// This look is under Increase Contrast (``contrasted()``).
    public private(set) var increasedContrast = false

    public static let light = Look(
        isDark: false, palette: .light, chrome: RGB(0xECECEC), panel: RGB(0xF6F6F6), surface: RGB(0xFFFFFF), surfacePop: RGB(0xFFFFFF), field: Tint(0xFFFFFF),
        text: Tint(0x191919), textSecondary: Tint(0x565656), textTertiary: Tint(0x6C6C6C),
        separator: Tint(0x191919, alpha: 0.09), separatorStrong: Tint(0x191919, alpha: 0.15), separatorDashed: Tint(0x191919, alpha: 0.30),
        fillPressed: Tint(0x191919, alpha: 0.13), fillChosen: Tint(0x191919, alpha: 0.075), fillHover: Tint(0x191919, alpha: 0.045),
        fillWell: Tint(0x191919, alpha: 0.04), fillWellStrong: Tint(0x191919, alpha: 0.08), focusHalo: Tint(0x4482AD), textSelection: Tint(0x191919, alpha: 0.15),
        link: RGB(0x2F6690), error: RGB(0xB3261E), errorHover: RGB(0xA1221B), errorPressed: RGB(0x8F1E18), onError: RGB(0xFFFFFF),
        inverseHover: RGB(0x2F2F30), inversePressed: RGB(0x454547), onInverse: RGB(0xF5F7FF), ink: RGB(0x191919),
        diffAdd: Tint(0x2E7D4F, alpha: 0.10), diffDel: Tint(0xB3261E, alpha: 0.10)
    ).withTerminalInk()

    public static let dark = Look(
        isDark: true, palette: .dark, chrome: RGB(0x121212), panel: RGB(0x191919), surface: RGB(0x1E1E1E), surfacePop: RGB(0x262626), field: Tint(0xFFFFFF, alpha: 0.03),
        text: Tint(0xF5F7FF), textSecondary: Tint(0xF5F7FF, alpha: 0.72), textTertiary: Tint(0xF5F7FF, alpha: 0.55),
        separator: Tint(0xFFFFFF, alpha: 0.08), separatorStrong: Tint(0xFFFFFF, alpha: 0.14), separatorDashed: Tint(0xFFFFFF, alpha: 0.32),
        fillPressed: Tint(0xFFFFFF, alpha: 0.14), fillChosen: Tint(0xFFFFFF, alpha: 0.09), fillHover: Tint(0xFFFFFF, alpha: 0.05),
        fillWell: Tint(0xFFFFFF, alpha: 0.04), fillWellStrong: Tint(0xFFFFFF, alpha: 0.09), focusHalo: Tint(0x86B8D4), textSelection: Tint(0xFFFFFF, alpha: 0.20),
        link: RGB(0x9CC7DF), error: RGB(0xF2938A), errorHover: RGB(0xDC877F), errorPressed: RGB(0xC77B73), onError: RGB(0x191919),
        inverseHover: RGB(0xDFE1E8), inversePressed: RGB(0xC9CBD1), onInverse: RGB(0x191919), ink: RGB(0xFFFFFF),
        diffAdd: Tint(0x7DBE93, alpha: 0.16), diffDel: Tint(0xF2938A, alpha: 0.16)
    ).withTerminalInk()

    /// The page's ground: the design's `main`, the same as `surface`.
    public var canvas: RGB {
        surface
    }

    /// Between rows of data: the line itself, as the design has one.
    public var gridLine: Tint {
        separator
    }

    /// The design's `terminal`: the obsidian a terminal is drawn on in both looks.
    public var terminal: RGB {
        palette.background
    }

    /// Under selected text in a view without the keys or a window in the back: the same tint at half
    /// the strength, as the system quietens its own.
    public var textSelectionQuiet: Tint {
        Tint(textSelection.rgb, alpha: textSelection.alpha / 2)
    }

    /// The design's `pri`, what is turned over to ink: the primary action, a toast, a tooltip, the
    /// rail's count. The text's own ink as a ground.
    public var inverse: RGB {
        text.rgb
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

    /// A person's initial beside their handle: an outline in the strong hairline, the letter in ink.
    public var avatar: InkMark {
        InkMark(fill: nil, ink: text, edge: separatorStrong)
    }

    /// The Account view's header disc (the page's `.av`): the one initial on the hover fill under a
    /// hairline ring.
    public var headerAvatar: InkMark {
        InkMark(fill: fillHover, ink: text, edge: separator)
    }

    /// Selected text in the terminal: white at the dark look's strength over its obsidian, in both
    /// looks, as the terminal is dark in both.
    public static let terminalSelection = Tint(0xFFFFFF, alpha: 0.20)
    /// The terminal's idle cursor, its foreground at the dark look's tertiary strength, and at its
    /// secondary under Increase Contrast.
    public static let terminalIdle = (rest: 0.55, contrasted: 0.72)

    /// This look with its terminal's selection, `terminalSelection` over the terminal's background
    /// under its own foreground, and its idle cursor, its foreground at `idle` over that background:
    /// both opaque, fixed colours.
    private func withTerminalInk(idle: Double = Look.terminalIdle.rest) -> Look {
        var look = self
        let ground = palette.background
        look.palette.selection = SelectionInk(foreground: palette.foreground, background: ground.blended(toward: Self.terminalSelection.rgb, by: Self.terminalSelection.alpha))
        look.palette.idleCursor = ground.blended(toward: palette.foreground, by: idle)
        return look
    }

    /// This look under Increase Contrast: lines and edges stronger, tertiary text as strong as
    /// secondary, and the terminal's idle cursor too. The focus ring is opaque already.
    public func contrasted() -> Look {
        var look = self
        look.separator = Tint(separator.rgb, alpha: isDark ? 0.32 : 0.30)
        look.separatorStrong = Tint(separatorStrong.rgb, alpha: isDark ? 0.50 : 0.45)
        look.separatorDashed = look.separatorStrong
        look.textTertiary = textSecondary
        look.increasedContrast = true
        return look.withTerminalInk(idle: Self.terminalIdle.contrasted)
    }

    /// How strongly what is disabled, stale, pending or dragged is drawn: one strength for all.
    public static let dim = 0.45
    /// How strongly ink covers a pane that cannot take input.
    public static let scrim = 0.3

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
        /// The company's tile at the top of the rail, as the shell's ruling draws it (DESIGN-SYSTEM.md section 4).
        public static let tile = 8.0
        /// A box in a page: a card, a banner, a code block, a list's frame, a detail box, an empty
        /// state's tile, an agent's message, a chat card, an ask's card and a card on a board.
        public static let box = 12.0
        /// The chat box, the one floating card a page is written in.
        public static let chatBox = 14.0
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
            case (.raised, false): [Layer(y: 6, blur: 18, color: Tint(0x191919, alpha: 0.14)), Layer(y: 1, blur: 2, color: Tint(0x191919, alpha: 0.10))]
            case (.raised, true): [Layer(y: 8, blur: 22, color: Tint(0x000000, alpha: 0.55)), Layer(y: 1, blur: 2, color: Tint(0x000000, alpha: 0.5))]
            case (.floating, false): [Layer(y: 0, blur: 0, spread: 0.5, color: Tint(0x191919, alpha: 0.05)), Layer(y: 4, blur: 10, color: Tint(0x191919, alpha: 0.07)), Layer(y: 14, blur: 36, color: Tint(0x191919, alpha: 0.14))]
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
