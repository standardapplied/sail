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

/// The terminal's colours: light words on obsidian in both of the app's looks (`sail-plan/DESIGN-SYSTEM.md`, the `terminal`
/// token), the cursor in the words' ink. Its sixteen colours are what programs print, content and not the app's, and stay
/// Mast's dark set (`design-language.md` section 1.2.4, from Mast's `ansi.ts`). Slots 16 through 255 are libghostty-vt's
/// standard ones.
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

    /// Mast's dark colours, verbatim.
    static let ansi: [RGB] = [
        0x12171B, 0xE07B6F, 0x86B89A, 0xD2A24C, 0x93B3D7, 0xD08FA6, 0x7FBFCA, 0xC9C4BC,
        0x4A5560, 0xF0968A, 0xA3D1B3, 0xE6BA69, 0xAEC8E8, 0xE3A8BC, 0x9CD4DE, 0xF6F1E9,
    ].map(RGB.init)

    /// The dark look's terminal.
    public static let dark = Palette(foreground: RGB(0xF5F7FF), background: RGB(0x141416), cursor: RGB(0xF5F7FF), ansi: ansi, isDark: true)

    /// The light look's terminal: obsidian too, a step off the dark look's.
    public static let light = Palette(foreground: RGB(0xF5F7FF), background: RGB(0x18181A), cursor: RGB(0xF5F7FF), ansi: ansi, isDark: true)
}
