#if canImport(Metal)
import Foundation
import SailRenderer
import SailSurface
import SailVT

/// One fixture's bytes drawn offscreen at scale 2 in JetBrains Mono 15 pt, in one theme, against
/// its golden PNG: the comparison the Mac's renderer tests make, so a picture a
/// machine draws is held to the picture the Mac drew. A pixel differs when any channel
/// differs by more than 8 of 255; a frame fails when more than 0.1% of its pixels differ. The same
/// OS and GPU draw bit for bit the same; the bound absorbs Core Text's antialiasing changing
/// between OS releases and rounding between GPUs, while a wrong colour, a missing glyph or a cell
/// out of place changes far more than 0.1% of these small grids. An emoji's own pixels change with
/// the system's emoji font, so its cells are left out of that comparison and must instead hold
/// colour: a missing emoji fails, a redrawn one does not. Another system than the one that drew the
/// goldens draws the wide characters JetBrains Mono lacks from its own fallback fonts (macOS and iOS
/// 26 pick another form of 漢 than 27 does): such a fixture is held, as whole, to a golden that system
/// drew, kept beside the others under the system's major version (``goldens(of:beside:)``).
public struct RenderedGolden: Sendable {
    public typealias Area = (x: Range<Int>, y: Range<Int>)

    public static let themes: [(name: String, palette: Palette)] = [("dark", .dark), ("light", .light)]
    public static let points = 15.0
    public static let scale = 2.0
    static let tolerance: UInt8 = 8
    static let allowedShare = 0.001

    public let name: String
    public let actual: RenderedImage
    /// The cells an emoji stands in that hold no colour.
    public let missing: [String]
    /// How far the frame is from its golden; nil when no golden could be read.
    public let difference: (pixels: Int, of: Int, image: RenderedImage)?

    public var allowed: Double {
        Double(difference?.of ?? 0) * Self.allowedShare
    }

    /// Where the golden of `name` is: the folder beside `frames` named for this system's major
    /// version (`os-26` on macOS and iOS 26) when it holds one, for a fixture that system draws its
    /// own way, else `frames`.
    public static func goldens(of name: String, beside frames: URL) -> URL {
        let own = frames.deletingLastPathComponent().appending(path: "os-\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)")
        return FileManager.default.fileExists(atPath: own.appending(path: name + ".png").path) ? own : frames
    }

    /// Draws `fixture` in the theme at `theme` with `renderer` and compares it with the golden of
    /// its name in `goldens`.
    public init(_ fixture: VTFixtures.Fixture, theme: Int, renderer: TerminalRenderer, goldens: URL) throws {
        let (themeName, palette) = Self.themes[theme]
        name = "\(fixture.name)-\(themeName)"
        let screen = try Screen(size: GridSize(columns: fixture.columns, rows: fixture.rows), scrollbackBytes: 1 << 20, palette: palette)
        _ = screen.feed(try fixture.bytes)
        let frame = try screen.frame()
        let actual = try renderer.image(of: frame, overlay: Overlay(), size: renderer.metrics.pixels(of: frame.size))
        self.actual = actual
        let emoji = Self.emojiCells(frame, renderer.metrics)
        missing = emoji.filter { !Self.holdsColour(actual, $0) }.map { "\($0)" }
        difference = (try? Data(contentsOf: goldens.appending(path: name + ".png"))).flatMap(RenderedImage.init(png:)).map {
            Self.masked(actual, emoji).difference(from: Self.masked($0, emoji), tolerance: Self.tolerance)
        }
    }

    /// The pixel boxes of the cells holding an emoji (a cluster that starts with an emoji or a
    /// regional indicator).
    public static func emojiCells(_ frame: ScreenFrame, _ metrics: CellMetrics) -> [Area] {
        frame.rows.enumerated().flatMap { y, row in
            row.cells.enumerated().compactMap { x, cell -> Area? in
                guard cell.width == .wide, let first = cell.grapheme.unicodeScalars.first,
                      first.properties.isEmojiPresentation || (0x1F1E6 ... 0x1F1FF).contains(first.value)
                else { return nil }
                let origin = metrics.origin(of: CellPoint(x: x, y: y))
                return (origin.x ..< origin.x + 2 * metrics.width, origin.y ..< origin.y + metrics.height)
            }
        }
    }

    public static func holdsColour(_ image: RenderedImage, _ area: Area) -> Bool {
        area.y.contains { y in
            area.x.contains { x in
                let base = (y * image.width + x) * 4
                let (r, g, b) = (Int(image.bgra[base + 2]), Int(image.bgra[base + 1]), Int(image.bgra[base]))
                return max(abs(r - g), abs(g - b), abs(r - b)) > 60
            }
        }
    }

    static func masked(_ image: RenderedImage, _ areas: [Area]) -> RenderedImage {
        var bytes = image.bgra
        for area in areas {
            for y in area.y where y < image.height {
                for x in area.x where x < image.width {
                    bytes.replaceSubrange((y * image.width + x) * 4 ..< (y * image.width + x) * 4 + 4, with: [0, 0, 0, 255])
                }
            }
        }
        return RenderedImage(width: image.width, height: image.height, bgra: bytes)
    }
}

extension CellMetrics {
    /// The pixels a grid of `size` fills, padding included.
    public func pixels(of size: GridSize) -> PixelSize {
        PixelSize(width: 2 * padding.width + size.columns * width, height: 2 * padding.height + size.rows * height)
    }
}
#endif
