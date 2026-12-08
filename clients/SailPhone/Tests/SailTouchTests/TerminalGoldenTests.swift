import CoreText
import Foundation
import SailKitTestSupport
import SailRenderer
import Testing

/// The Mac's goldens, on the simulator: every SailKit fixture's bytes drawn offscreen by the
/// shared renderer through the simulator's Metal and iOS's Core Text, in dark and light, match
/// the PNG the Mac's renderer tests hold, as ``RenderedGolden`` compares them. A fixture whose
/// glyphs iOS draws from other fallback fonts than macOS (a Han character in the form iOS picks)
/// is held the same way to the PNG of its name under `Tests/Goldens/frames` here, which the
/// simulator drew: the cells stand where the Mac's do, the glyph is iOS's. A run leaves each
/// picture in `SAIL_FRAMES_OUT`, and a difference image beside a failing one. The iOS 26.3.1
/// simulator runtime ships Apple Color Emoji as a seven-glyph stub in `Fonts/Core` (the full font
/// is a separate file it never maps to the name), so it draws every emoji as one small box: there
/// the emoji cells are a known issue, recorded and not failing, and everywhere else they must
/// hold colour.
@MainActor
@Suite struct TerminalGoldenTests {
    static let macs = TouchTests.fonts.deletingLastPathComponent().appending(path: "Tests/Goldens/frames")
    static let own = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Goldens/frames")
    /// One renderer draws every fixture: its shaders are compiled once.
    static let renderer: Result<TerminalRenderer, any Error> = Result { try TerminalRenderer(fonts: TerminalFonts(directory: TouchTests.fonts), points: RenderedGolden.points, scale: RenderedGolden.scale) }

    /// Whether Core Text's emoji font tells two emoji apart: the stub maps every character to one glyph.
    static let drawsEmoji: Bool = {
        let font = CTFontCreateForString(CTFontCreateWithName("Helvetica" as CFString, 30, nil), "\u{1F600}" as CFString, CFRange(location: 0, length: 2))
        var characters: [UniChar] = Array("\u{1F600}\u{1F44D}".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        return CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count) && glyphs[0] != glyphs[2]
    }()

    static func goldens(of name: String) -> URL {
        FileManager.default.fileExists(atPath: own.appending(path: name + ".png").path) ? own : macs
    }

    @Test(arguments: try VTFixtures.all(), [0, 1])
    func aFixtureIsDrawnAsTheMacDrewIt(fixture: VTFixtures.Fixture, theme: Int) throws {
        let name = "\(fixture.name)-\(RenderedGolden.themes[theme].name)"
        let drawn = try RenderedGolden(fixture, theme: theme, renderer: try Self.renderer.get(), goldens: Self.goldens(of: name))
        Self.leave(drawn.actual, drawn.name)
        withKnownIssue("this runtime's emoji font is a stub", isIntermittent: true) {
            #expect(drawn.missing.isEmpty, "\(drawn.name): nothing is drawn at \(drawn.missing)")
        } when: {
            !Self.drawsEmoji
        }
        let difference = try #require(drawn.difference, "no golden \(drawn.name).png")
        if Double(difference.pixels) > drawn.allowed { Self.leave(difference.image, drawn.name + "-diff") }
        #expect(
            Double(difference.pixels) <= drawn.allowed, "\(drawn.name): \(difference.pixels) of \(difference.of) pixels differ (\(Int(drawn.allowed)) allowed)"
        )
    }

    @Test func onlyTheFixturesIOSDrawsItsOwnWayHaveAGoldenOfItsOwn() throws {
        let held = try FileManager.default.contentsOfDirectory(atPath: Self.own.path).sorted()
        #expect(held == ["wide-cjk-dark.png", "wide-cjk-light.png"])
    }

    private static func leave(_ image: RenderedImage, _ name: String) {
        guard let directory = ProcessInfo.processInfo.environment["SAIL_FRAMES_OUT"].map({ URL(filePath: $0) }), let png = image.png() else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appending(path: name + ".png"))
    }
}
