import Foundation
@testable import SailPanels
import Testing

/// The rich editor's outline of a Markdown file (``MarkdownOutline``): its lines, every byte of each kept with its own line break,
/// and its blocks, each a run of whole lines, together covering the file exactly; what the editor would not draw faithfully kept
/// as an opaque block; and an edit read again only around where it fell, ending as a fresh read of the edited text would.
@Suite struct MarkdownOutlineTests {
    /// Every Markdown file of the repository: the outline of each covers it byte for byte, and its blocks join into it again.
    @Test func everyMarkdownFileOfTheRepositoryIsCoveredExactly() throws {
        let files = MarkdownCorpus.repositoryFiles()
        #expect(files.count > 10)
        for url in files {
            let text = try String(contentsOf: url, encoding: .utf8)
            MarkdownCorpus.expectCovered(text, named: url.lastPathComponent)
        }
    }

    @Test func everyAwkwardFileIsCoveredExactly() {
        for (name, text) in MarkdownCorpus.awkward {
            MarkdownCorpus.expectCovered(text, named: name)
        }
    }

    @Test func linesKeepTheirOwnBreaksAndAnEndWithoutOne() {
        let outline = MarkdownOutline("a\r\nb\rc\nd" as NSString)
        let parts = outline.lines.map { [$0.start, $0.end, $0.next] }
        #expect(parts == [[0, 1, 3], [3, 4, 5], [5, 6, 7], [7, 8, 8]])
        let ended = MarkdownOutline("a\n" as NSString)
        #expect(ended.lines.map(\.next) == [2, 2])
    }

    @Test func blocksAreReadAsTheEditorDrawsThem() {
        let text = """
        ---
        title: x
        ---
        # One
        Two
        ===
        para one
        para two

        - a
          - nested
        * [ ] task
        1. first

        > quoted
        ```swift
        let a = 1
        ```
        | a | b |
        |---|---|
        | 1 | 2 |

        <div>
        x
        </div>

        [ref]: https://example.com
        ***
            indented code
        """
        let kinds = MarkdownOutline(text as NSString).blocks.map(\.kind)
        let expected: [MarkdownOutline.Kind] = [
            .opaque(.frontMatter), .heading(level: 1, setext: false), .heading(level: 1, setext: true), .paragraph, .blank, .item, .item, .item,
            .item, .blank, .quote, .code, .opaque(.table), .blank, .opaque(.html), .blank, .opaque(.definition), .rule, .opaque(.indentedCode),
        ]
        #expect(kinds == expected)
    }

    @Test func aDashUnderWordsIsAHeadingAndAfterABlankLineARule() {
        let kinds = MarkdownOutline("Words\n---\n\n---\n" as NSString).blocks.map(\.kind)
        #expect(kinds == [.heading(level: 2, setext: true), .blank, .rule, .blank])
    }

    @Test func anUnclosedFenceRunsToTheEndAndAnUnclosedFrontMatterIsARule() {
        #expect(MarkdownOutline("```\na\n\nb" as NSString).blocks.map(\.kind) == [.code])
        #expect(MarkdownOutline("---\na" as NSString).blocks.map(\.kind) == [.rule, .paragraph])
    }

    @Test func aFenceWithBackticksInsideClosesOnlyOnItsOwnLength() {
        let text = "````\n```\ninner\n```\n````\nafter"
        let outline = MarkdownOutline(text as NSString)
        #expect(outline.blocks.map(\.kind) == [.code, .paragraph])
        #expect(outline.blocks.map(\.lines) == [0 ..< 5, 5 ..< 6])
    }

    @Test func anOrderedItemNotAtOneGoesOnWithAParagraph() {
        #expect(MarkdownOutline("The year\n2026. was long" as NSString).blocks.map(\.kind) == [.paragraph])
        #expect(MarkdownOutline("Steps\n1. one" as NSString).blocks.map(\.kind) == [.paragraph, .item])
    }

    /// Random edits, one after another, of every awkward file: the outline read again around each edit is the outline of the
    /// edited text, its moves since the first read held over them all.
    @Test func anEditReadAgainAroundItEndsAsAFreshRead() {
        var random = MarkdownCorpus.Seeded(seed: 7)
        let pieces = ["x", "\n", "\n\n", "# ", "- ", "```", "---", "|---|", "> ", "**", "\r\n", "", "1. ", "   ", "<div>", "[a]: b"]
        for (name, original) in MarkdownCorpus.awkward {
            var text = original as NSString
            var outline = MarkdownOutline(text)
            for _ in 0 ..< 60 {
                let length = text.length
                let at = random.next(in: 0 ... length)
                let span = random.next(in: 0 ... min(30, length - at))
                let piece = pieces[random.next(in: 0 ... pieces.count - 1)]
                let replaced = NSRange(location: at, length: span)
                guard MarkdownCorpus.splitsNoPair(text, replaced) else { continue }
                let edited = text.replacingCharacters(in: replaced, with: piece) as NSString
                let changed = outline.edited(edited, replaced: replaced, length: (piece as NSString).length)
                let fresh = MarkdownOutline(edited)
                #expect(outline == fresh, "\(name): \(replaced) with \(piece.debugDescription)")
                #expect(changed.upperBound <= outline.blocks.count)
                text = edited
            }
        }
    }

    /// A word typed in one paragraph of a long file is read again in that paragraph, not through the file.
    @Test func typingInALongFileReadsAgainOnlyTheBlockTyped() {
        let paragraph = "Words of a paragraph that goes on.\nIts second line.\n\n"
        let text = String(repeating: paragraph, count: 4000) as NSString
        var outline = MarkdownOutline(text)
        let at = paragraph.utf16.count * 2000 + 5
        let edited = text.replacingCharacters(in: NSRange(location: at, length: 0), with: "x") as NSString
        let changed = outline.edited(edited, replaced: NSRange(location: at, length: 0), length: 1)
        #expect(changed.count <= 3)
        #expect(outline.lastRead <= 8)
        #expect(outline == MarkdownOutline(edited))
    }

    /// A keystroke in a long table (an opaque block) repaints the lines it changed, not the table.
    @Test func typingInALongTableRepaintsOnlyItsLine() {
        let text = ("| a | b |\n|---|---|\n" + String(repeating: "| 1 | 2 |\n", count: 500)) as NSString
        var outline = MarkdownOutline(text)
        let at = text.range(of: "| 1 | 2 |").location + 2 + 10 * 250
        let edited = text.replacingCharacters(in: NSRange(location: at, length: 0), with: "x") as NSString
        outline.edited(edited, replaced: NSRange(location: at, length: 0), length: 1)
        #expect(outline.repaint.count <= 2 && outline.repaint.contains(outline.line(at: at)))
        #expect(outline == MarkdownOutline(edited))
    }

    @Test func aLineIsFoundFromAnOffsetAndABlockFromALine() {
        let outline = MarkdownOutline("# a\n\nb\nc" as NSString)
        #expect([0, 3, 4, 5, 7, 8].map { outline.line(at: $0) } == [0, 0, 1, 2, 3, 3])
        #expect((0 ..< 4).map { outline.block(atLine: $0) } == [0, 1, 2, 2])
        #expect(outline.range(of: 2) == NSRange(location: 5, length: 3))
    }
}

/// The files the Markdown suites read: the repository's own, and awkward ones written for them.
enum MarkdownCorpus {
    static func repositoryFiles() -> [URL] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 {
            root.deleteLastPathComponent()
        }
        let skipped: Set<String> = [".build", ".git", "node_modules", ".sail-worktrees", "build", "DerivedData"]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walk {
            if skipped.contains(url.lastPathComponent) {
                walk.skipDescendants()
            } else if url.pathExtension == "md" {
                found.append(url)
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    static let awkward: [(String, String)] = [
        ("empty", ""),
        ("one newline", "\n"),
        ("no final newline", "# Title\n\nWords without an end"),
        ("crlf", "# Title\r\n\r\n- one\r\n- two\r\n\r\nPara\r\n"),
        ("lone cr", "a\rb\r\rc"),
        ("mixed markers", "- a\n* b\n+ c\n\n1. one\n3) three\n10. ten\n"),
        ("nested lists", "- a\n  - b\n    - c\n      1. d\n  - e\n- f\n\n  para in item\n\n    - deep\n"),
        ("tasks", "- [ ] open\n- [x] done\n* [X] Done too\n- [ ]\n- [] not a task\n"),
        ("setext heads", "Title\n=====\n\nSub\n---\nTwo lines\nof heading\n===\n"),
        ("atx closing", "# Title #\n## Sub ##   \n###### Six\n####### seven\n#notheading\n   # indented\n"),
        ("table", "| a | b |\n|:--|--:|\n| 1 | 2 |\nafter\n\nx | y\n--|--\n"),
        ("html", "<!-- a\n\nb -->\n<details>\n<summary>x</summary>\n\nbody\n</details>\n<pre>\n\n</pre>\n"),
        ("front matter", "---\ntitle: x\nlist:\n  - a\n---\n# Body\n"),
        ("toml front matter", "+++\na = 1\n+++\ntext\n"),
        ("definitions", "[a]: https://a.example\n[b]: <https://b.example> \"T\"\n\n[^1]: A note\n    goes on\n\nText[^1] and [link][a].\n"),
        ("trailing spaces", "line with break  \nnext line\t\n  \n\t\nend   "),
        ("emoji", "# 🚢 Ship\n\n- 👩🏽‍💻 dev **bold 🎉** _x_\n\n👍🏼👍🏼\n"),
        ("rtl", "# مرحبا\n\nשלום **עולם** and English\n"),
        ("fences", "```\n``` not a close\n````\n```\n\n~~~ruby\n~~~~\n~~~\n\n``` js\n`inline` ``x``\n```\n    ```\n    indented\n    ```\n"),
        ("long line", String(repeating: "word **strong** _em_ `code` [l](u) ", count: 400) + "\n"),
        ("escapes", "\\# not heading\n\\- not item\n\\*not em\\*\n1\\. not ordered\n"),
        ("quotes", "> a\n> > b\n>c\n> - item\nlazy\n\n>\n"),
        ("rules", "***\n- - -\n___\n * * *\n"),
        ("indented", "    code\n\n\tcode tab\npara\n    not code\n"),
        ("inline", "**a** __b__ *c* _d_ ***e*** ~~f~~ `g` ``h ` i`` [j](k \"t\") [l][m] <https://n> ![o](p) snake_case_word 2*3*4\n"),
        ("blank runs", "\n\n\na\n\n\n\nb\n\n"),
        ("spaces only", "   \n \t \n"),
        ("headings in lists", "- # heading in item\n- > quote in item\n"),
    ]

    /// The outline of `text` covers it exactly: lines end to end, blocks end to end over every line, and the blocks' ranges join
    /// into the text again.
    static func expectCovered(_ text: String, named name: String) {
        let source = text as NSString
        let outline = MarkdownOutline(source)
        var at = 0
        for line in outline.lines {
            #expect(line.start == at && line.start <= line.end && line.end <= line.next, "\(name): line at \(at)")
            at = line.next
        }
        #expect(at == source.length, "\(name): lines end at \(at) of \(source.length)")
        var next = 0
        var joined = ""
        for index in outline.blocks.indices {
            let block = outline.blocks[index]
            #expect(block.lines.lowerBound == next && !block.lines.isEmpty, "\(name): block \(index)")
            next = block.lines.upperBound
            joined += source.substring(with: outline.range(of: index))
        }
        #expect(next == outline.lines.count, "\(name): blocks end at line \(next) of \(outline.lines.count)")
        #expect(joined == text, "\(name): the blocks join into the file")
    }

    /// Whether replacing `range` keeps every surrogate pair whole, as the text view's own edits do.
    static func splitsNoPair(_ text: NSString, _ range: NSRange) -> Bool {
        func whole(_ at: Int) -> Bool {
            guard at > 0, at < text.length else { return true }
            return !(UTF16.isLeadSurrogate(text.character(at: at - 1)) && UTF16.isTrailSurrogate(text.character(at: at)))
        }
        return whole(range.location) && whole(NSMaxRange(range))
    }

    /// A small seeded generator, so a failing run fails again.
    struct Seeded {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        }

        mutating func next(in range: ClosedRange<Int>) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(state % span)
        }
    }
}
