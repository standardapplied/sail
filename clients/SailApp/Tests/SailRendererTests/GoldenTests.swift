import Foundation
import SailKitTestSupport
@testable import SailRenderer
import SailSurface
import SailVT
import Testing

/// Scenario 1: the bytes of each fixture ``RenderedGolden/fixtures()`` names, drawn offscreen in
/// dark and light, match the golden PNG as ``RenderedGolden`` compares them. The goldens are the
/// ones macOS 27 drew. Every run leaves its images in `SAIL_FRAMES_OUT`, and a difference image
/// beside a failing one.
@Suite struct GoldenTests {
    init() {
        ExitWatch.install()
    }

    @Test(arguments: try RenderedGolden.fixtures(), [0, 1])
    func eachFixtureMatchesItsGolden(fixture: VTFixtures.Fixture, theme: Int) throws {
        let drawn = try RenderedGolden(fixture, theme: theme, renderer: makeRenderer(), goldens: Paths.goldens)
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
}
