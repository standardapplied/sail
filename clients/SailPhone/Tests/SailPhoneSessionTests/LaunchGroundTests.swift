import Foundation
import SailTouchLook
import Testing

/// The system's launch screen stands in the look's `surface`, light and dark, so the launch's own screen takes over from it with no
/// step of colour: the bundle's colour set (`ci/Assets.xcassets/LaunchGround.colorset`, named by `ci/Info.plist`) holds exactly the
/// look's values.
struct LaunchGroundTests {
    private static let ci = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "ci")

    private struct ColourSet: Decodable {
        struct Entry: Decodable {
            struct Appearance: Decodable {
                let value: String
            }

            struct Colour: Decodable {
                let components: [String: String]
            }

            let appearances: [Appearance]?
            let color: Colour
        }

        let colors: [Entry]
    }

    /// `0xRR` channels as the design's `#rrggbb`, and the alpha.
    private static func said(_ components: [String: String]) -> String {
        let channel = { (name: String) -> String in String((components[name] ?? "").lowercased().dropFirst(2)) }
        return "#" + channel("red") + channel("green") + channel("blue") + " " + (components["alpha"] ?? "")
    }

    @Test func theLaunchScreensGroundIsTheLooksSurfaceInBothAppearances() throws {
        let data = try Data(contentsOf: Self.ci.appending(path: "Assets.xcassets/LaunchGround.colorset/Contents.json"))
        let colours = try JSONDecoder().decode(ColourSet.self, from: data).colors
        let light = try #require(colours.first { $0.appearances == nil }), dark = try #require(colours.first { $0.appearances?.first?.value == "dark" })
        #expect(colours.count == 2)
        #expect(Self.said(light.color.components) == "\(Look.light.surface) 1.000")
        #expect(Self.said(dark.color.components) == "\(Look.dark.surface) 1.000")
        let plist = try #require(NSDictionary(contentsOf: Self.ci.appending(path: "Info.plist")))
        #expect((plist["UILaunchScreen"] as? [String: String])?["UIColorName"] == "LaunchGround")
    }
}
