import SailVT

extension Palette {
    /// A terminal palette of the light scheme, dark words on paper, apart from both of the app's: what a test changes to where it
    /// wants a palette no look of the app's has.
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

    /// The palette the VT fixtures' goldens were recorded in, light words on obsidian with Mast's dark colours: the fixtures pin
    /// what the parser makes of their bytes, not the app's look, so a change of the app's palettes leaves them as they are.
    public static let fixture: Palette = {
        var fixture = Palette.dark
        fixture.foreground = RGB(0xF5F7FF)
        fixture.background = RGB(0x141416)
        fixture.cursor = RGB(0xF5F7FF)
        fixture.selection = nil
        fixture.idleCursor = nil
        fixture.ansi = [
            0x12171B, 0xE07B6F, 0x86B89A, 0xD2A24C, 0x93B3D7, 0xD08FA6, 0x7FBFCA, 0xC9C4BC,
            0x4A5560, 0xF0968A, 0xA3D1B3, 0xE6BA69, 0xAEC8E8, 0xE3A8BC, 0x9CD4DE, 0xF6F1E9,
        ].map(RGB.init)
        return fixture
    }()
}
