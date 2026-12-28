import Foundation
import SailKitTestSupport
@testable import SailRenderer
import SailSurface
import SailVT
import Testing

/// Scenario 1: every SailKit fixture's bytes, drawn offscreen in dark and light, match the golden
/// PNG as ``RenderedGolden`` compares them. The goldens are the ones macOS 27 drew. A fixture whose
/// glyphs macOS 26 draws from another fallback font (a Han character in the form it picks) is held
/// the same way to the PNG of its name under `Goldens/os-26`, which macOS 26 drew. Every run
/// leaves its images in `SAIL_FRAMES_OUT`, and a difference image beside a failing one.
@Suite struct GoldenTests {
    init() {
        ExitWatch.install()
    }

    @Test(arguments: try VTFixtures.all(), [0, 1])
    func eachFixtureMatchesItsGolden(fixture: VTFixtures.Fixture, theme: Int) throws {
        let name = "\(fixture.name)-\(RenderedGolden.themes[theme].name)"
        let drawn = try RenderedGolden(fixture, theme: theme, renderer: makeRenderer(), goldens: RenderedGolden.goldens(of: name, beside: Paths.goldens))
        drawn.actual.write(drawn.name)
        #expect(drawn.missing.isEmpty, "\(drawn.name): nothing is drawn at \(drawn.missing)")
        if Paths.recording { return }
        guard let difference = drawn.difference else {
            Issue.record("no golden \(drawn.name).png: the frame drawn is \(Paths.out.appending(path: drawn.name + ".png").path)")
            return
        }
        if Double(difference.pixels) > drawn.allowed { difference.image.write(drawn.name + "-diff") }
        #expect(
            Double(difference.pixels) <= drawn.allowed, "\(drawn.name): \(difference.pixels) of \(difference.of) pixels differ (\(Int(drawn.allowed)) allowed)"
        )
    }

    @Test func onlyTheFixtures26DrawsItsOwnWayHaveAGoldenOfItsOwn() throws {
        let held = try FileManager.default.contentsOfDirectory(atPath: Paths.package.appending(path: "Tests/Goldens/os-26").path).sorted()
        #expect(held == ["wide-cjk-dark.png", "wide-cjk-light.png"])
    }
}
