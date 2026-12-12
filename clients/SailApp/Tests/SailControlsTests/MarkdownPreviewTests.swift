import AppKit
import SailChat
@testable import SailControls
import SailKitTestSupport
import SailLook
import Testing

/// A Markdown file read as a page: its blocks drawn as the conversation draws them, its first two
/// headings in the page's titles while the conversation's stay the body's, its links only the
/// conversation's; read off the main thread, cut where a file runs past the units or the blocks it
/// draws, whatever its shape; a change of look draws it again where it stood, laid out once, and a
/// width laid out again lays out no block.
@MainActor @Suite(.serialized) struct MarkdownPreviewTests {
    init() {
        ExitWatch.install()
    }

    static func preview(_ look: Look = .light) throws -> MarkdownPreview {
        MarkdownPreview(look: look, mono: try ControlsTests.mono(), titles: try TitleFont(directory: ControlsTests.fonts))
    }

    static func shown(_ preview: MarkdownPreview, _ markdown: String) async throws {
        preview.show(markdown as NSString)
        let reading = try #require(preview.reading)
        await reading.value
    }

    @Test func aDocumentsFirstHeadingsAreTitlesAndTheConversationsAreNot() throws {
        let mono = try ControlsTests.mono(), titles = try TitleFont(directory: ControlsTests.fonts)
        let chat = ChatInk(look: .light, mono: mono), page = ChatInk(look: .light, mono: mono, titles: titles)
        for level in 1 ... 6 {
            #expect(chat.heading(level).font == NSFont.interface(.body.weighted(.semibold)), "the conversation's heading \(level) changed")
        }
        #expect(page.heading(1).font == TextSetting.title(.title, titles).font && page.heading(2).font == TextSetting.title(.heading, titles).font)
        #expect(page.heading(3).font == chat.heading(3).font)
    }

    @Test func theTextIsReadIntoTheConversationsBlocks() async throws {
        let preview = try Self.preview()
        let markdown = "# Tide\n\nSome **words**.\n\n- one\n- two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```sh\nrun\n```\n\n---\n"
        try await Self.shown(preview, markdown)
        #expect(preview.blocks == MessageBlocks.split(markdown) && preview.stack.views.count == preview.blocks.count)
        #expect(preview.cut.isHidden, "a short file says it was cut")
        preview.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
        preview.layoutSubtreeIfNeeded()
        let page = try #require(preview.scroll.documentView)
        #expect(Double(preview.stack.frame.minY) == MarkdownPreview.margin && page.frame.height >= preview.stack.frame.maxY + MarkdownPreview.margin)
        let column = ChatColumn(pane: Double(preview.scroll.contentSize.width))
        #expect(Double(preview.stack.frame.minX) == column.start && Double(preview.stack.frame.width) == column.width, "the blocks stand at \(preview.stack.frame), not in the column")
    }

    /// A newer text read before an older one's blocks are drawn: only the newer's are.
    @Test func aNewerTextDropsTheOneStillBeingRead() async throws {
        let preview = try Self.preview()
        preview.show("# old\n" as NSString)
        let old = try #require(preview.reading)
        try await Self.shown(preview, "# new\n")
        await old.value
        #expect(preview.blocks == [.heading(level: 1, text: "new")])
    }

    /// Past ``MarkdownPreview/most`` units the main thread copies no more, and what is read ends at
    /// its last line's end, or where a line longer still was cut.
    @Test func aFileLongerThanItReadsIsCutAtALineAndSaysSo() async throws {
        let line = String(repeating: "x", count: 99) + "\n", markdown = String(repeating: line, count: MarkdownPreview.most / 100 + 10)
        let (start, whole) = MarkdownPreview.start(of: markdown as NSString)
        #expect(!whole && (start as NSString).length == MarkdownPreview.most && markdown.hasPrefix(start))
        #expect(MarkdownPreview.start(of: "short") == ("short", true))
        let read = MarkdownPreview.read(start, whole: false)
        #expect(!read.whole && read.blocks == MessageBlocks.split(String(start[...start.lastIndex(of: "\n")!])))
        let oneLine = String(repeating: "y", count: MarkdownPreview.most + 5)
        #expect(MarkdownPreview.start(of: oneLine as NSString).start.count == MarkdownPreview.most)
        let preview = try Self.preview()
        try await Self.shown(preview, markdown)
        #expect(!preview.cut.isHidden && preview.cut.stringValue == "Preview shows the start of this file. Raw shows the whole file.")
    }

    /// The blocks drawn, every table row and block in a list or a quote counted, a list item twice.
    static func counted(_ blocks: [MessageBlocks.Block]) -> Int {
        blocks.reduce(0) { sum, block in
            switch block {
            case let .list(_, items): sum + 1 + items.reduce(0) { $0 + 2 + counted($1) }
            case let .quote(inner): sum + 1 + counted(inner)
            case let .table(table): sum + 1 + table.rows.count
            case .paragraph, .heading, .code, .rule: sum + 1
            }
        }
    }

    /// The views under `view`, itself among them.
    static func views(_ view: NSView) -> Int {
        1 + view.subviews.reduce(0) { $0 + views($1) }
    }

    /// A file of a hundred thousand tiny blocks, of one list of as many items, of a table of as many
    /// rows, or nested as deep as Markdown reads, draws at most ``MarkdownPreview/mostBlocks`` and
    /// says it was cut, its views as bounded: what the main thread makes and lays out, at a width
    /// and again at a change of look, is the same whatever the file. The time each takes is printed,
    /// not judged, as it is the machine's.
    @Test(arguments: [
        ("tiny blocks", String(repeating: "a\n\n", count: 100_000)),
        ("one long list", String(repeating: "- x\n", count: 60_000)),
        ("one long table", "| a | b |\n|---|---|\n" + String(repeating: "| 1 | 2 |\n", count: 25_000)),
        ("deep lists", String(repeating: (0 ..< 8).map { String(repeating: "  ", count: $0) + "- x" }.joined(separator: "\n") + "\n", count: 8000)),
        ("deep quotes", String(repeating: "> > > > > > > > x\n\n", count: 12_000)),
    ])
    func anyShapeOfFileDrawsABoundedPage(_ shape: String, _ markdown: String) async throws {
        let preview = try Self.preview()
        preview.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        try await Self.shown(preview, markdown)
        let drawn = Self.counted(preview.blocks), blocks = preview.blocks
        #expect(drawn <= MarkdownPreview.mostBlocks && drawn >= MarkdownPreview.mostBlocks - 10, "\(shape): \(drawn) blocks drawn")
        #expect(!preview.cut.isHidden, "\(shape): the page does not say it was cut")
        let fresh = try Self.preview()
        fresh.frame = preview.frame
        let clock = ContinuousClock()
        let made = clock.measure {
            fresh.show(blocks, whole: false)
            fresh.layoutSubtreeIfNeeded()
        }
        let narrowed = clock.measure {
            fresh.setFrameSize(NSSize(width: 420, height: 400))
            fresh.layoutSubtreeIfNeeded()
        }
        let repainted = clock.measure {
            fresh.look = .dark
            fresh.layoutSubtreeIfNeeded()
        }
        let views = Self.views(fresh)
        print("\(shape): \(drawn) blocks, \(views) views; made \(made), narrowed \(narrowed), drawn again \(repainted)")
        #expect(views <= 4 * MarkdownPreview.mostBlocks, "\(shape): \(views) views made")
    }

    /// A link is the conversation's, opened only for `http`, `https` and `mailto`: a `file:` link or
    /// another app's scheme is words, never opened.
    @Test func onlyTheConversationsLinksAreLinks() async throws {
        let preview = try Self.preview()
        try await Self.shown(preview, "[web](https://example.com) [mail](mailto:a@example.com) [disk](file:///etc/passwd) [app](myapp://open) [plain](http://example.com)")
        let paragraph = try #require(preview.stack.views.first as? Paragraph), storage = try #require(paragraph.text.textStorage)
        var links: [String] = []
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let url = value as? URL { links.append(url.absoluteString) }
        }
        #expect(links == ["https://example.com", "mailto:a@example.com", "http://example.com"], "links: \(links)")
        let app = try #require(URL(string: "myapp://open"))
        #expect(InlineText.opens(URL(filePath: "/etc/passwd")) == nil && InlineText.opens(app) == nil)
    }

    /// A change of look makes the blocks again in it, the person kept where they were, each block
    /// laid out once; a layout at the same width lays out no block again.
    @Test func aChangeOfLookDrawsItAgainWhereItStood() async throws {
        let preview = try Self.preview()
        preview.frame = NSRect(x: 0, y: 0, width: 500, height: 200)
        try await Self.shown(preview, (1 ... 40).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
        preview.layoutSubtreeIfNeeded()
        let page = try #require(preview.scroll.documentView)
        preview.scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        let before = preview.stack, passes = LayoutPasses.ran
        preview.look = .dark
        preview.layoutSubtreeIfNeeded()
        #expect(preview.stack !== before && preview.stack.superview === page && before.superview == nil)
        #expect(preview.stack.layouts == preview.stack.views.count, "the blocks were laid out \(preview.stack.layouts) times for \(preview.stack.views.count)")
        #expect(preview.scroll.contentView.bounds.minY == 300, "the page moved to \(preview.scroll.contentView.bounds.minY)")
        #expect(LayoutPasses.said(since: passes) == "MarkdownPreview 1", "laid out: \(LayoutPasses.said(since: passes) ?? "nothing")")
        preview.needsLayout = true
        preview.layoutSubtreeIfNeeded()
        #expect(preview.stack.layouts == preview.stack.views.count, "a layout at the same width laid the blocks out again")
        #expect(preview.layer?.backgroundColor == NSColor(Tint(Look.dark.canvas)).cgColor)
    }
}
