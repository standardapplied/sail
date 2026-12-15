import AppKit
import Foundation
import SailAPI
@testable import SailShell
import Testing

/// A picked image made the logo the server takes, with no window: cut to the square at its middle, drawn no larger than the app's
/// largest, halved until it is no more than the server's bytes, and refused, before anything is sent, where it is no image, smaller
/// than the server's least side or too detailed to fit.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LogoImageTests {
    /// A PNG `width` by `height` pixels; `noise` fills it with bytes no compression shrinks.
    static func png(width: Int, height: Int, noise: Bool = false) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let bytes = try #require(bitmap.bitmapData)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        for index in 0 ..< bitmap.bytesPerRow * height {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes[index] = noise ? UInt8(truncatingIfNeeded: seed >> 33) : (index % 4 == 3 ? 255 : 128)
        }
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private static func side(_ result: Result<Data, LogoImage.Refusal>) throws -> (width: Int, height: Int, bytes: Int) {
        let png = try result.get()
        let bitmap = try #require(NSBitmapImageRep(data: png))
        return (bitmap.pixelsWide, bitmap.pixelsHigh, png.count)
    }

    @Test func aWideImageIsCutSquareAtTheLargestSide() throws {
        let drawn = try Self.side(LogoImage.squarePNG(try Self.png(width: 1600, height: 900)))
        #expect(drawn.width == LogoImage.largest && drawn.height == LogoImage.largest)
    }

    @Test func aSmallImageKeepsItsSide() throws {
        let drawn = try Self.side(LogoImage.squarePNG(try Self.png(width: 40, height: 90)))
        #expect(drawn.width == 40 && drawn.height == 40)
    }

    /// An image whose PNG is more than the server's bytes at the largest side is drawn in halves until it fits.
    @Test func aDetailedImageIsHalvedUntilItFits() throws {
        let drawn = try Self.side(LogoImage.squarePNG(try Self.png(width: 600, height: 600, noise: true)))
        #expect(drawn.width < LogoImage.largest && drawn.width == drawn.height && drawn.width >= ServerLogo.sides.lowerBound && drawn.bytes <= ServerLogo.mostBytes)
    }

    @Test func whatCannotBeALogoIsRefused() throws {
        #expect(LogoImage.squarePNG(Data("<html>".utf8)) == .failure(.notAnImage))
        #expect(LogoImage.squarePNG(try Self.png(width: 31, height: 400)) == .failure(.tooSmall))
    }

    /// A drawing with no pixels of its own, an SVG, is drawn at the largest side.
    @Test func aDrawingIsDrawnAtTheLargestSide() throws {
        let svg = Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="20" height="10" fill="#333"/></svg>"##.utf8)
        let drawn = try Self.side(LogoImage.squarePNG(svg))
        #expect(drawn.width == LogoImage.largest && drawn.height == LogoImage.largest)
    }
}
