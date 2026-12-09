import AppKit
import SailControls
import SailLook

/// `swift run SailGallery <folder>`: every component's contact sheet, light and dark, written into
/// the folder as PNGs and their paths printed; nothing shown, no Dock icon, no Apple Event.
MainActor.assumeIsolated {
    guard CommandLine.arguments.count == 2 else {
        FileHandle.standardError.write(Data("usage: SailGallery <folder>\n".utf8))
        exit(2)
    }
    NSApplication.shared.setActivationPolicy(.prohibited)
    Motion.shared.reduced = true
    do {
        let gallery = Gallery(mono: try LabelFont(directory: Gallery.fonts), entries: GalleryEntry.all)
        for url in try gallery.write(to: URL(filePath: CommandLine.arguments[1])) {
            print(url.path)
        }
    } catch {
        FileHandle.standardError.write(Data("SailGallery: \(error)\n".utf8))
        exit(1)
    }
}
