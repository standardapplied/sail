import AppKit
import SailControls
import SailLook

/// The components' contact sheets for the owner's eye: for each entry and each look, one PNG of
/// its specimens in a labelled grid, drawn offscreen at 2x from the production views, each put in
/// its state through the inputs the view itself takes (the pointer put over it as the drive puts
/// it, a press's highlight, the keys given to it, a choice made). No window is shown: each specimen
/// stands in a window of its own that is never ordered in, so each may hold the keys.
@MainActor
struct Gallery {
    static let looks: [(name: String, look: Look)] = [("light", .light), ("dark", .dark)]
    static let scale = 2.0
    /// Round each specimen, the ground it stands on.
    static let room = Look.Space.s
    static let margin = Look.Space.x3l, across = Look.Space.xxl, down = Look.Space.xl, captionGap = Look.Space.s

    let mono: LabelFont
    let entries: [GalleryEntry]

    /// The app's own fonts, beside its sources.
    static let fonts = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fonts")

    /// Every entry's sheet in every look: its file's name and its image.
    func sheets() -> [(file: String, image: NSBitmapImageRep)] {
        entries.flatMap { entry in
            Self.looks.compactMap { look in
                sheet(entry, look: look.look).map { ("\(entry.name)-\(look.name).png", $0) }
            }
        }
    }

    /// Every sheet written into `folder` as a PNG; the files' paths.
    func write(to folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try sheets().map { file, image in
            let url = folder.appending(path: file)
            guard let png = image.representation(using: .png, properties: [:]) else { throw GalleryError.unencoded(file) }
            try png.write(to: url)
            return url
        }
    }

    /// `entry`'s sheet in `look`.
    func sheet(_ entry: GalleryEntry, look: Look) -> NSBitmapImageRep? {
        let cells = entry.specimens(look, mono).compactMap { specimen in
            Self.render(specimen, look: look).map { (specimen.label, $0) }
        }
        return ContactSheet(title: entry.title, cells: cells, columns: entry.columns, look: look, mono: mono).drawn(scale: Self.scale)
    }

    /// `specimen` in a window of its own on the surface, put in its state, drawn.
    static func render(_ specimen: Specimen, look: Look) -> NSBitmapImageRep? {
        let size = specimen.size
        let ground = Ground(look: look, frame: NSRect(x: 0, y: 0, width: Double(size.width) + 2 * room, height: Double(size.height) + 2 * room))
        specimen.view.frame = NSRect(x: room, y: room, width: Double(size.width), height: Double(size.height))
        ground.addSubview(specimen.view)
        let window = GalleryWindow(contentRect: ground.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: look.palette.isDark ? .darkAqua : .aqua)
        window.contentView = ground
        ground.layoutSubtreeIfNeeded()
        if specimen.rightToLeft {
            direct(ground)
            ground.layoutSubtreeIfNeeded()
        }
        specimen.put(window)
        return ground.drawn(scale: scale)
    }

    /// `root` and every view in it laid out right to left.
    static func direct(_ root: NSView) {
        root.userInterfaceLayoutDirection = .rightToLeft
        root.needsLayout = true
        root.subviews.forEach(direct)
    }
}

enum GalleryError: Error {
    case unencoded(String)
}

/// One component on the sheet: its file's name, its title, how many specimens a line, and its
/// specimens in a look.
@MainActor
struct GalleryEntry {
    let name: String
    let title: String
    let columns: Int
    let specimens: @MainActor (Look, LabelFont) -> [Specimen]
}

/// The component in one state: its caption, the view, its size, whether it reads right to left,
/// and what puts it in its state once it stands in its window.
@MainActor
struct Specimen {
    let label: String
    let view: NSView
    let size: NSSize
    var rightToLeft = false
    var put: @MainActor (NSWindow) -> Void = { _ in }
}

/// A window that holds the keys for the specimen in it without ever being shown.
final class GalleryWindow: NSWindow {
    override var isKeyWindow: Bool {
        true
    }

    override var canBecomeKey: Bool {
        true
    }
}

/// The surface, read from the top.
final class Ground: NSView {
    let look: Look

    init(look: Look, frame: NSRect) {
        self.look = look
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
    }
}

extension NSView {
    /// This view drawn at `scale` pixels a point, in sRGB.
    func drawn(scale: Double) -> NSBitmapImageRep? {
        layoutSubtreeIfNeeded()
        guard bounds.width > 0, bounds.height > 0, let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((Double(bounds.width) * scale).rounded()), pixelsHigh: Int((Double(bounds.height) * scale).rounded()), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )?.retagging(with: .sRGB) else { return nil }
        image.size = bounds.size
        cacheDisplay(in: bounds, to: image)
        return image
    }
}
