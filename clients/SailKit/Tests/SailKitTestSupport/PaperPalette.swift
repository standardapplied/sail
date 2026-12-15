import SailVT

extension Palette {
    /// A terminal palette of the light scheme, dark words on paper: the app's terminals are obsidian in both looks, so a test of
    /// what a scheme's change tells a program changes to this one.
    public static let paper: Palette = {
        var paper = Palette.light
        paper.foreground = RGB(0x0E1217)
        paper.background = RGB(0xF8FAFC)
        paper.cursor = RGB(0x0E1217)
        paper.ansi = [
            0x0E1217, 0xB42318, 0x256E4A, 0x8A5800, 0x31608F, 0x9D4260, 0x17646F, 0x6D7277,
            0x383E43, 0x8F1C12, 0x1D5A3C, 0x6E4600, 0x274D73, 0x7E344D, 0x125058, 0x0E1217,
        ].map(RGB.init)
        paper.isDark = false
        return paper
    }()
}
