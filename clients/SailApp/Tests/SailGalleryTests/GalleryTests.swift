import AppKit
import SailControls
@testable import SailGallery
import SailKitTestSupport
import SailLook
import Testing

/// The gallery draws every component it lists, in both looks, offscreen: each specimen at 2x, its
/// room round it, not blank; each sheet as big as its grid of them, captions and title.
@MainActor @Suite struct GalleryTests {
    init() {
        ExitWatch.install()
    }

    @Test func everyEntryDrawsEachSpecimenInBothLooks() throws {
        let mono = try LabelFont(directory: Gallery.fonts)
        #expect(GalleryEntry.all.map(\.name) == ["thread-row", "board-card", "board", "board-menus", "inbox-row", "inbox", "inbox-menus", "ask-card", "channel-row", "members-button", "channel-header", "channel-header-3", "new-channel", "add-people", "thread-header", "thread-computer", "thread-files", "message-row", "markdown-preview", "line-icons", "status-glyphs", "corners", "environment", "template-card", "build-card", "template-edit", "change-environment", "band", "rail", "window"])
        for entry in GalleryEntry.all {
            for (name, look) in Gallery.looks {
                for specimen in entry.specimens(look, mono) {
                    let size = specimen.size, said = "\(entry.name) \(name) \(specimen.label)"
                    let image = try #require(Gallery.render(specimen, look: look), "\(said) drew nothing")
                    #expect(image.pixelsWide == Int(2 * (Double(size.width) + 2 * Gallery.room)) && image.pixelsHigh == Int(2 * (Double(size.height) + 2 * Gallery.room)), "\(said): \(image.pixelsWide) × \(image.pixelsHigh)")
                    #expect(Self.inked(image, on: look), "\(said) is only its ground")
                }
            }
        }
    }

    @Test func eachSheetIsItsGridAtTwiceItsPoints() throws {
        let mono = try LabelFont(directory: Gallery.fonts)
        let gallery = Gallery(mono: mono, entries: GalleryEntry.all)
        let sheets = gallery.sheets()
        #expect(sheets.map(\.file) == GalleryEntry.all.flatMap { ["\($0.name)-light.png", "\($0.name)-dark.png"] })
        for ((file, image), (entry, look)) in zip(sheets, GalleryEntry.all.flatMap { entry in Gallery.looks.map { (entry, $0.look) } }) {
            let sizes = entry.specimens(look, mono).map { NSSize(width: Double($0.size.width) + 2 * Gallery.room, height: Double($0.size.height) + 2 * Gallery.room) }
            let lines = stride(from: 0, to: sizes.count, by: entry.columns).map { Array(sizes[$0 ..< min($0 + entry.columns, sizes.count)]) }
            let widths = (0 ..< entry.columns).map { column in lines.compactMap { $0.dropFirst(column).first }.map { Double($0.width) }.max() ?? 0 }
            let heights = lines.map { line in TextStyle.eyebrow.lineHeight + Gallery.captionGap + (line.map { Double($0.height) }.max() ?? 0) }
            let width = 2 * Gallery.margin + widths.reduce(0, +) + Double(entry.columns - 1) * Gallery.across
            let height = 2 * Gallery.margin + TextStyle<TextFace.Sans>.labelStrong.lineHeight + Gallery.down + heights.reduce(0, +) + Double(lines.count - 1) * Gallery.down
            #expect(image.pixelsWide == Int(2 * width) && image.pixelsHigh == Int(2 * height), "\(file): \(image.pixelsWide) × \(image.pixelsHigh), not \(2 * width) × \(2 * height)")
            #expect(Self.inked(image, on: look), "\(file) is blank")
        }
    }

    /// Whether any pixel of `image` is not `look`'s surface.
    static func inked(_ image: NSBitmapImageRep, on look: Look) -> Bool {
        let want = [look.surface.red, look.surface.green, look.surface.blue].map(Int.init)
        for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: image.pixelsWide, by: 2) {
                guard let colour = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let found = [colour.redComponent, colour.greenComponent, colour.blueComponent].map { Int(($0 * 255).rounded()) }
                if zip(found, want).contains(where: { abs($0 - $1) > 2 }) { return true }
            }
        }
        return false
    }
}
