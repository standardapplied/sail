import AppKit
import SailChat
@testable import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminalWire
import Testing

/// A Markdown file in its pane, with no window: its title offers Preview and Raw where no other
/// file's does; the preview shows the text as typed, and switching keeps the text, its unsaved state
/// and its selection; clean, it follows the file; a change of look paints both. The keys and the
/// remembered choice, which need a window and a workbench, are ``FilePaneTests``'.
@MainActor @Suite struct FilePaneMarkdownTests {
    init() {
        ExitWatch.install()
    }

    /// The pane, its frames answered by hand: `name`, of `kind`, holding `bytes`, read whole.
    @MainActor final class Opened {
        let pane: FilePane
        var sent: [Frame] = []
        var version = 0

        init(_ name: String, bytes: [UInt8], kind: FileKind = .file, look: Look = .light) throws {
            let path = FileName("/home/dev/workspace/" + name)
            let entry = FileEntry(name: FileName(name), kind: .known(kind), target: .known(.none), size: Int64(bytes.count), mtimeNanos: 0, mode: 0o100644)
            pane = FilePane(path: path, entry: entry, workspace: "dock", look: look, mono: try LabelFont(directory: LookTests.fonts), titles: try TitleFont(directory: LookTests.fonts))
            pane.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            pane.send = { [weak self] in self?.sent += $0 }
            pane.open()
            if sent.isEmpty { return }
            try answer(bytes)
        }

        /// `name` holding `text`, once the view holds all of it.
        convenience init(_ name: String, _ text: String, look: Look = .light) async throws {
            try self.init(name, bytes: Array(text.utf8), look: look)
            #expect(await RunnerTabTests.until(10) { self.pane.editor.isEditable }, "\(name) never became whole: \(self.pane.editor.string)")
        }

        /// The last read asked answered with `text`, the file at a new version.
        func answer(_ text: String) throws {
            try answer(Array(text.utf8))
        }

        func answer(_ bytes: [UInt8]) throws {
            let read = try #require(sent.reversed().lazy.compactMap { frame -> Int32? in if case let .filesRead(id, _, _, _) = frame { id } else { nil } }.first)
            version += 1
            _ = pane.takes(.filesData(id: read, version: "v\(version)", bytes: bytes, eof: true, whole: true, digest: "d\(version)"))
        }

        /// The preview's blocks, once it has read the text now.
        func previewed() async -> [MessageBlocks.Block] {
            await pane.preview.reading?.value
            return pane.preview.blocks
        }
    }

    @Test func onlyAMarkdownFilesTitleOffersPreviewAndRaw() async throws {
        for (name, markdown) in [("README.md", true), ("notes.MARKDOWN", true), ("Guide.Md", true), ("tide.ts", false), ("md", false), ("README.md.txt", false)] {
            let opened = try await Opened(name, "# Tide\n")
            let pane = opened.pane
            #expect(pane.header.markdown == markdown && pane.header.mode.isHidden == !markdown, "\(name): the switch shows \(!pane.header.mode.isHidden)")
            #expect(pane.preview.isHidden == !markdown && pane.scroll.isHidden == markdown, "\(name): Preview is not what a Markdown file opens in, or another file shows one")
            #expect(pane.keyView === (markdown ? pane.preview : pane.editor))
            let item = NSMenuItem(title: "", action: #selector(FilePane.toggleMarkdown(_:)), keyEquivalent: "")
            #expect(pane.validateMenuItem(item) == markdown && item.title == "Show Raw", "\(name): View offers \(item.title), \(pane.validateMenuItem(item))")
        }
        let accessibility = try await Opened("README.md", "").pane.header.mode
        #expect(accessibility.accessibilityLabel() == "View" && accessibility.buttons.map { $0.accessibilityLabel() } == ["Preview", "Raw"])
    }

    /// A `.md` that is not text (bytes that are not, an image, a link to nothing) offers neither the
    /// switch nor View's item, which would do nothing; ⇧⌘P there changes nothing.
    @Test func aMarkdownFileThatIsNotTextOffersNoSwitch() async throws {
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 7, count: 64)
        for (label, opened) in [
            ("not text", try Opened("README.md", bytes: [0, 1, 2, 0, 255, 0] + Array(repeating: 0, count: 64))),
            ("an image", try Opened("README.md", bytes: png)),
            ("a link to nothing", try Opened("README.md", bytes: [], kind: .missing)),
        ] {
            let pane = opened.pane
            #expect(await RunnerTabTests.until(10) { pane.sentenceWords != nil || !pane.image.isHidden }, "\(label): \(pane.editor.string)")
            let item = NSMenuItem(title: "", action: #selector(FilePane.toggleMarkdown(_:)), keyEquivalent: "")
            #expect(!pane.validateMenuItem(item) && pane.header.mode.isHidden && pane.preview.isHidden, "\(label): Preview and Raw are offered")
            pane.toggleMarkdown(nil)
            #expect(pane.mode == .preview, "\(label): ⇧⌘P changed the mode")
        }
    }

    /// The person's last choice is kept in the defaults given, Preview before any or for a value
    /// not known.
    @Test func theLastChoiceIsKept() throws {
        let suite = "sail.markdown-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(MarkdownMode.stored(in: defaults) == .preview)
        MarkdownMode.raw.store(in: defaults)
        #expect(MarkdownMode.stored(in: defaults) == .raw && defaults.string(forKey: "files.markdownMode") == "raw")
        defaults.set("sideways", forKey: "files.markdownMode")
        #expect(MarkdownMode.stored(in: defaults) == .preview)
    }

    /// Typed in Raw, the hidden preview reads nothing; it reads the text once, when shown.
    @Test func typingInRawReadsNothingIntoThePreview() async throws {
        let opened = try await Opened("README.md", "# Tide\n")
        let pane = opened.pane
        _ = await opened.previewed()
        pane.mode = .raw
        let reads = pane.preview.reads
        for key in ["a", "b", "c"] { pane.editor.insertText(key, replacementRange: NSRange(location: 7, length: 0)) }
        #expect(pane.preview.reads == reads && pane.preview.reading == nil, "typing in Raw read the text into the hidden preview")
        pane.mode = .preview
        #expect(pane.preview.reads == reads + 1)
    }

    /// ⌘S from the preview of a file longer than it draws writes the whole text, as typed.
    @Test func saveFromThePreviewWritesTheWholeOfALongFile() async throws {
        let long = "# Long\n\n" + String(repeating: "A line of a long file.\n", count: MarkdownPreview.most / 20)
        let opened = try await Opened("README.md", long)
        let pane = opened.pane
        _ = await opened.previewed()
        #expect(!pane.preview.cut.isHidden)
        pane.editor.insertText("Mine.\n", replacementRange: NSRange(location: 0, length: 0))
        let before = opened.sent.count
        #expect(pane.preview.tryToPerform(#selector(FilePane.saveDocument(_:)), with: nil))
        let size = opened.sent.dropFirst(before).lazy.compactMap { frame -> Int64? in if case let .filesWrite(_, _, _, _, size) = frame { size } else { nil } }.first
        #expect(size == Int64(("Mine.\n" + long).utf8.count), "the save wrote \(size ?? 0) bytes")
    }

    /// The header lays the switch out before Close, the name given what is left.
    @Test func theSwitchStandsBeforeClose() async throws {
        let header = try await Opened("README.md", "").pane.header
        header.frame = NSRect(x: 0, y: 0, width: 520, height: Look.Size.bar - Look.hairline)
        header.layoutSubtreeIfNeeded()
        let close = header.close.alignmentRect(forFrame: header.close.frame)
        #expect(abs(Double(header.mode.frame.maxX) - (Double(close.minX) - Look.Space.s)) < 0.5 && header.mode.frame.height == ButtonSize.small.height)
        #expect(header.name.frame.maxX <= header.mode.frame.minX, "the name runs under the switch")
    }

    /// Typed in Raw, the preview shows the text as typed; switching either way keeps the text, its
    /// unsaved state, its undo and its selection, and writes nothing.
    @Test func switchingKeepsTheTypedTextAndThePreviewShowsIt() async throws {
        let opened = try await Opened("README.md", "# Tide\n")
        let pane = opened.pane
        #expect(await opened.previewed() == [.heading(level: 1, text: "Tide")])
        pane.header.mode.step(1)
        #expect(pane.mode == .raw && !pane.scroll.isHidden && pane.preview.isHidden && pane.keyView === pane.editor)
        pane.editor.setSelectedRange(NSRange(location: 7, length: 0))
        pane.editor.insertText("\nMine, *unsaved*.", replacementRange: NSRange(location: 7, length: 0))
        let typed = pane.editor.string, selection = NSRange(location: 2, length: 4)
        pane.editor.setSelectedRange(selection)
        let sentBefore = opened.sent.count
        #expect(pane.unsaved && pane.header.unsaved)
        pane.toggleMarkdown(nil)
        #expect(pane.mode == .preview && pane.preview.isHidden == false && pane.scroll.isHidden)
        #expect(await opened.previewed() == [.heading(level: 1, text: "Tide"), .paragraph("Mine, *unsaved*.")], "the preview does not show what was typed")
        #expect(pane.unsaved && pane.header.unsaved && pane.editor.string == typed, "Preview changed the text or marked it clean")
        pane.header.mode.step(-1)
        pane.header.mode.step(1)
        #expect(pane.mode == .raw && pane.editor.string == typed && pane.unsaved && pane.editor.selectedRange() == selection, "back in Raw the selection is \(pane.editor.selectedRange())")
        #expect(pane.editor.undoManager?.canUndo != false)
        #expect(opened.sent.count == sentBefore, "switching sent \(opened.sent.dropFirst(sentBefore))")
    }

    /// ⌘S with the preview holding the keys reaches the pane up the responder chain and saves the
    /// text as typed, as in Raw.
    @Test func saveFromThePreviewSavesTheText() async throws {
        let opened = try await Opened("README.md", "# Tide\n")
        let pane = opened.pane
        pane.editor.insertText("Mine.\n", replacementRange: NSRange(location: 7, length: 0))
        #expect(pane.mode == .preview && pane.unsaved)
        let before = opened.sent.count
        #expect(pane.preview.tryToPerform(#selector(FilePane.saveDocument(_:)), with: nil), "⌘S from the preview reached nothing")
        let written = opened.sent.dropFirst(before).flatMap { frame -> [UInt8] in if case let .putChunk(_, _, bytes) = frame { bytes } else { [] } }
        #expect(String(decoding: written, as: UTF8.self) == "# Tide\nMine.\n", "the save wrote \(String(decoding: written, as: UTF8.self))")
    }

    /// Clean, a change on the workspace is read and the preview shows it; unsaved, it is only said,
    /// the line over the preview too.
    @Test func cleanThePreviewFollowsTheFile() async throws {
        let opened = try await Opened("README.md", "# One\n")
        let pane = opened.pane
        #expect(await opened.previewed() == [.heading(level: 1, text: "One")])
        _ = pane.takes(.filesChanged(paths: [pane.path]))
        try opened.answer("# Two\n")
        #expect(await RunnerTabTests.until(10) { pane.editor.string == "# Two\n" })
        #expect(await opened.previewed() == [.heading(level: 1, text: "Two")], "a clean preview did not follow the file")
        pane.editor.insertText("x", replacementRange: NSRange(location: 6, length: 0))
        _ = pane.takes(.filesChanged(paths: [pane.path]))
        try opened.answer("# Three\n")
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "Changed on the workspace while you typed." })
        #expect(await opened.previewed() == [.heading(level: 1, text: "Two"), .paragraph("x")] && pane.unsaved)
        pane.layoutSubtreeIfNeeded()
        #expect(pane.preview.frame.minY >= FilePane.lineHeight, "the line is not over the preview")
    }

    /// A change of look paints the preview while it shows and the text's view always; a hidden
    /// preview is painted when next shown, and nothing is laid out more than once a change.
    @Test func aChangeOfLookPaintsBothModes() async throws {
        let opened = try await Opened("README.md", "# Tide\n\nWords.\n")
        let pane = opened.pane
        _ = await opened.previewed()
        pane.layoutSubtreeIfNeeded()
        var passes = LayoutPasses.ran
        pane.look = .dark
        pane.layoutSubtreeIfNeeded()
        #expect(pane.preview.look == .dark && pane.editor.backgroundColor == NSColor(Tint(Look.dark.surface)))
        #expect(LayoutPasses.said(since: passes) == "MarkdownPreview 1", "laid out: \(LayoutPasses.said(since: passes) ?? "nothing")")
        pane.mode = .raw
        pane.layoutSubtreeIfNeeded()
        let stack = pane.preview.stack
        passes = LayoutPasses.ran
        pane.look = .light
        pane.layoutSubtreeIfNeeded()
        #expect(pane.preview.look == .dark && pane.preview.stack === stack, "a hidden preview was painted")
        #expect(pane.editor.backgroundColor == NSColor(Tint(Look.light.surface)) && LayoutPasses.said(since: passes) == nil)
        pane.mode = .preview
        pane.layoutSubtreeIfNeeded()
        #expect(pane.preview.look == .light && pane.preview.stack !== stack)
    }
}
