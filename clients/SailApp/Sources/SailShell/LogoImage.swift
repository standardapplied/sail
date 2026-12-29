import AppKit
import SailAPI

/// A picked image made the logo the server takes (WIRE.md 4n, as the owner ruled: the app converts whatever the person picks): any
/// image this Mac reads (PNG, JPEG, HEIC, WebP, AVIF, SVG, PDF) cut to the square at its middle and drawn as a PNG of at most
/// ``largest`` pixels a side, smaller in halves until it is no more than the server's bytes, never under the server's least side.
/// What cannot be made one is refused here, in the person's words, before anything is sent. It reads, decodes and draws, so it
/// is asked off the main actor.
enum LogoImage {
    /// Why a picked file cannot be the logo.
    enum Refusal: Error, Equatable {
        case notAnImage, tooSmall, tooLarge

        var said: String {
            switch self {
            case .notAnImage: "Sail cannot read this file as an image. Choose a PNG, JPEG, HEIC or SVG."
            case .tooSmall: "A logo is at least \(ServerLogo.sides.lowerBound) pixels on each side. Choose a larger image."
            case .tooLarge: "This image is too detailed to send as a logo of \(ServerLogo.mostBytes / 1024) KB. Choose a simpler one."
            }
        }
    }

    /// The side a logo is drawn at, at most: twice the largest the app shows it, well inside the server's most.
    static let largest = 512

    /// The file at `url`, read inside the scope its picker gave it, as the logo the server takes; one that cannot be read is no
    /// image.
    static func squarePNG(at url: URL) -> Result<Data, Refusal> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return .failure(.notAnImage) }
        return squarePNG(data)
    }

    /// `data` as the logo the server takes, or why it cannot be one.
    static func squarePNG(_ data: Data) -> Result<Data, Refusal> {
        guard let image = NSImage(data: data), image.isValid, image.size.width > 0, image.size.height > 0 else { return .failure(.notAnImage) }
        let source = side(of: image)
        guard source >= ServerLogo.sides.lowerBound else { return .failure(.tooSmall) }
        var side = min(source, largest)
        while side >= ServerLogo.sides.lowerBound {
            guard let png = drawn(image, side: side) else { return .failure(.notAnImage) }
            if png.count <= ServerLogo.mostBytes { return .success(png) }
            side /= 2
        }
        return .failure(.tooLarge)
    }

    /// The shorter side, in pixels, of the image's largest bitmap; a drawing with none of its own (SVG, PDF) is drawn at the largest.
    private static func side(of image: NSImage) -> Int {
        let bitmaps = image.representations.filter { $0.pixelsWide > 0 && $0.pixelsHigh > 0 }
        guard let best = bitmaps.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }) else { return largest }
        return min(best.pixelsWide, best.pixelsHigh)
    }

    /// `image` filling a square `side` pixels across, its middle kept, as PNG bytes.
    private static func drawn(_ image: NSImage, side: Int) -> Data? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let square = Double(side), scale = square / min(Double(image.size.width), Double(image.size.height))
        let width = Double(image.size.width) * scale, height = Double(image.size.height) * scale
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: (square - width) / 2, y: (square - height) / 2, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
