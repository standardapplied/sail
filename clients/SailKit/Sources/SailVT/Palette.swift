/// Selected text's fixed colours, as a theme's selection background and foreground are in Ghostty:
/// the same whatever colours a program set on the cells, so a selection stays readable on any of
/// them.
public struct SelectionInk: Equatable, Sendable {
    public let foreground: RGB
    public let background: RGB

    public init(foreground: RGB, background: RGB) {
        self.foreground = foreground
        self.background = background
    }
}

/// The terminal's colours, following the app's look (`sail-plan/DESIGN-SYSTEM.md` section 3.3, "Terminal (follows the theme)"):
/// dark words on white in the light look, light words on obsidian in the dark; the cursor in the words' ink, the selection and the
/// idle cursor fixed, opaque colours, and the sixteen colours a program prints each at least 4.5:1 on its ground, the light look's
/// brights darker than its normals, black included, and the dark look's lighter. Slots 16 through 255 are libghostty-vt's standard ones.
public struct Palette: Equatable, Sendable {
    public var foreground: RGB
    public var background: RGB
    public var cursor: RGB
    /// Selected text's colours; nil draws a selection inverted, each cell's colours swapped.
    public var selection: SelectionInk? = nil
    /// The cursor's colour where it marks no keys (a view without them, or a terminal that ended);
    /// nil keeps `cursor`.
    public var idleCursor: RGB? = nil
    /// Black, red, green, yellow, blue, magenta, cyan and white, then their bright variants.
    public var ansi: [RGB]
    /// What a program is told the terminal's scheme is.
    public var isDark: Bool

    /// How far a dim colour moves toward the background.
    public static let dimming = 0.45

    /// The light look's terminal.
    public static let light = Palette(
        foreground: RGB(0x0E1217), background: RGB(0xFFFFFF), cursor: RGB(0x0E1217),
        selection: SelectionInk(foreground: RGB(0x0E1217), background: RGB(0xDBDBDC)), idleCursor: RGB(0x62676C),
        ansi: [
            0x6D7277, 0xB6322B, 0x0A7E3A, 0x886108, 0x016ABE, 0xA43687, 0x117780, 0x5F6469,
            0x0E1217, 0xA40007, 0x00672C, 0x6F4F07, 0x00569D, 0x930975, 0x076169, 0x383E43,
        ].map(RGB.init),
        isDark: false
    )

    /// The dark look's terminal.
    public static let dark = Palette(
        foreground: RGB(0xF6F1E9), background: RGB(0x0E1216), cursor: RGB(0xF6F1E9),
        selection: SelectionInk(foreground: RGB(0xF6F1E9), background: RGB(0x414344)), idleCursor: RGB(0x94999E),
        ansi: [
            0x858A8F, 0xEF7F72, 0x5BBD74, 0xD29922, 0x5EA8F9, 0xDE80C0, 0x17BAC8, 0xD4D0CA,
            0x94999E, 0xFDA296, 0x7CD591, 0xE9B452, 0x8EC2FD, 0xF59CD8, 0x2AD5E5, 0xF6F1E9,
        ].map(RGB.init),
        isDark: true
    )
}
