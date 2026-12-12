import AppKit
import SailControls
import SailLook
import SailShell

/// A Markdown file in its pane: its title with the switch between Preview and Raw, each chosen,
/// unsaved, under the pointer, narrow and right to left; and a README read as a page, wide and
/// narrow, and cut where a file is longer than the preview draws.
@MainActor
extension GalleryEntry {
    static let markdownPreview = GalleryEntry(name: "markdown-preview", title: "Markdown preview", columns: 2, specimens: markdownPreviews)

    /// The page's widths: a pane's beside the terminals, and narrow; and the view's height over a
    /// file longer than the preview draws.
    static let pageWide = 640.0, pageNarrow = 400.0, pageEnd = 420.0
    static let readme = """
    # Tide

    Tide keeps a **workspace's files** in step with the Mac you read them on. It watches the folder, sends what changed, and never writes over text you have *not saved*.

    ## Install

    1. Clone the repository.
    2. Run `swift build -c release`.
    3. Put the binary on your `PATH`:
       - with Homebrew, `brew link tide`;
       - by hand, copy `.build/release/tide` to `/usr/local/bin`.

    ```sh
    tide watch ~/workspace --into /home/dev/workspace
    ```

    ## Options

    | Flag | What it does | Default |
    |:-----|:-------------|--------:|
    | `--into` | The folder on the workspace | none |
    | `--quiet` | Says nothing but errors | off |
    | `--every` | Seconds between checks | 2 |

    > Tide never deletes a file it did not make. A file deleted on one side is *said*, not followed.

    ### Contributing

    Read [the guide](https://example.com/tide/contributing) first, then open a pull request. ~~Email patches~~ are no longer taken.

    ---

    Released under the MIT licence.
    """

    static func markdownPreviews(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titles = try? TitleFont(directory: Gallery.fonts) else { return [] }
        func header(_ label: String, _ mode: MarkdownMode, unsaved: Bool = false, pose: Pose = Pose(), put: @escaping @MainActor (FileHeader) -> Void = { _ in }) -> Specimen {
            let header = FileHeader(look: look)
            header.title(folder: "harbor/docs/", file: "README.md", path: "/home/dev/workspace/harbor/docs/README.md")
            header.markdown = true
            header.mode.chosen = mode
            header.unsaved = unsaved
            let size = NSSize(width: pose.width ?? threadWide, height: Look.Size.bar - Look.hairline)
            header.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: header, size: size, rightToLeft: pose.rightToLeft) { _ in
                header.layoutSubtreeIfNeeded()
                put(header)
            }
        }
        /// The preview `width` wide, as tall as its page or `height` tall, scrolled to its end.
        func page(_ label: String, _ markdown: String, width: Double, height: Double? = nil) -> Specimen {
            let preview = MarkdownPreview(look: look, mono: mono, titles: titles)
            let (start, whole) = MarkdownPreview.start(of: markdown as NSString), read = MarkdownPreview.read(start, whole: whole)
            preview.show(read.blocks, whole: read.whole)
            preview.frame = NSRect(x: 0, y: 0, width: width, height: 0)
            preview.layoutSubtreeIfNeeded()
            let size = NSSize(width: width, height: height ?? Double(preview.scroll.documentView?.frame.height ?? 0))
            preview.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: preview, size: size) { _ in
                preview.layoutSubtreeIfNeeded()
                guard let page = preview.scroll.documentView, height != nil else { return }
                page.scroll(NSPoint(x: 0, y: page.bounds.maxY))
            }
        }
        let long = readme + "\n\n" + (1 ... MarkdownPreview.mostBlocks).map { "- Change \($0)" }.joined(separator: "\n")
        return [
            header("the title, Preview chosen", .preview),
            header("the title, Raw chosen", .raw),
            header("unsaved, Raw chosen", .raw, unsaved: true),
            header("Raw under the pointer", .preview) { header in Hover.put(over: header.mode, at: NSPoint(x: header.mode.rects[1].midX, y: header.mode.rects[1].midY)) },
            header("narrow", .preview, pose: Pose(width: threadNarrow - 120)),
            header("right to left", .preview, pose: Pose(rightToLeft: true)),
            page("a README, read as a page", readme, width: pageWide),
            page("narrow", readme, width: pageNarrow),
            page("a file longer than the preview draws, at its end", long, width: pageWide, height: pageEnd),
        ]
    }
}
