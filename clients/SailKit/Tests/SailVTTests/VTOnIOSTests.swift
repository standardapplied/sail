#if os(iOS)
import SailVT
import Testing

/// The pinned libghostty-vt links into an iOS build from its xcframework's iOS slices and works
/// there: run on the iOS simulator alone, so the "SailKit on iOS" lane names its proof.
@Suite struct VTOnIOSTests {
    @Test func theVTLibraryLinksOnIOSAndReadsBackTheCellsItWasFed() throws {
        #expect(LibraryVersion.loaded == "1.0.1")
        let screen = try Screen(size: GridSize(columns: 8, rows: 2), scrollbackBytes: 1 << 16, palette: .dark)
        _ = screen.feed(Array("iOS\r\n\u{1b}[31mé✓".utf8))
        let rows = try screen.frame().rows
        #expect(rows[0].cells.prefix(3).map(\.grapheme) == ["i", "O", "S"])
        #expect(rows[1].cells.prefix(2).map(\.grapheme) == ["é", "✓"] && rows[1].cells[0].foreground == Palette.dark.ansi[1])
        #expect(try screen.text() == "iOS\né✓")
    }
}
#endif
