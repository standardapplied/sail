import AppKit
import SailLook

/// A line icon drawn into a bitmap there and then, on the main thread: the one way a mark becomes
/// an image. An image left holding a drawing handler is drawn when and where AppKit pleases, and a
/// main-actor handler called off the main thread traps, as the card's mark did.
@MainActor
package enum MarkImage {
    /// `icon` in `ink`, `side` points square, at `scale` pixels a point.
    package static func bitmap(_ icon: LineIcon, side: Double, ink: Tint, scale: Double) -> CGImage? {
        var box = NSRect(x: 0, y: 0, width: side, height: side)
        let image = NSImage(size: box.size, flipped: true) { rect in
            Draw.icon(icon, in: rect, ink: ink)
            return true
        }
        return image.cgImage(forProposedRect: &box, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
    }

    /// An image `size` points large that `draw` paints there and then, unflipped, into a bitmap of
    /// two pixels a point; a template where AppKit inks it as the text around it.
    package static func drawn(_ size: NSSize, template: Bool = false, _ draw: () -> Void) -> NSImage {
        let image = NSImage(size: size)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((Double(size.width) * 2).rounded(.up)), pixelsHigh: Int((Double(size.height) * 2).rounded(.up)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return image }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(bitmap)
        image.isTemplate = template
        return image
    }

    /// The same as an image of `side` points, for a run of text: its bitmap already drawn.
    package static func image(_ icon: LineIcon, side: Double, ink: Tint, scale: Double) -> NSImage {
        let size = NSSize(width: side, height: side)
        return bitmap(icon, side: side, ink: ink, scale: scale).map { NSImage(cgImage: $0, size: size) } ?? NSImage(size: size)
    }
}
