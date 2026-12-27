import Foundation
@testable import SailPanels
import Testing

/// The rule every edit the rich editor answers holds (second review, 26 Dec), as a seeded property over random documents built from
/// the review's pieces (every kind of line, every inline mark, escapes, emoji, right-to-left words, the three line breaks) and the
/// text view's edits (Backspace, delete, replace, type, forward delete), the caret snapped and not, single and chained:
/// - a mark hidden before whose characters survive is still hidden after;
/// - no character that was a visible mark character becomes hidden (but for marks the person typed: shorthand, `**bold**` typed,
///   pairs on purpose; and a list's or a heading's lead an act makes, which hides the line's marker by design);
/// - the answer's selection stands inside the text and never inside a hidden mark (but right before an escape's backslash: the one
///   place to type before an escaped character at the edge of other hidden marks); the text stays whole UTF-16.
@Suite struct MarkdownMarksStayTests {
    struct Tally: CustomStringConvertible {
        var ops = 0
        var orphaned = 0
        var newlyHidden = 0
        var typedHidden = 0
        var selection = 0
        var broken = 0
        var examples: [String] = []

        var violations: Int {
            orphaned + newlyHidden + selection + broken
        }

        var description: String {
            "ops \(ops) orphaned \(orphaned) newly hidden \(newlyHidden) selection \(selection) utf16 \(broken) (typed-mark shorthand pairs \(typedHidden))"
        }
    }

    @Test func noEditLeavesAMarkBroken() {
        var tally = Tally()
        for snap in [false, true] {
            for small in [false, true] {
                MarkdownDriver.run(cases: 1500, seed: snap ? 7 : 3, snap: snap, small: small, into: &tally)
            }
        }
        print("MARKS-STAY single:", tally)
        #expect(tally.ops > 5000)
        #expect(tally.violations == 0, "\(tally) e.g. \(tally.examples.prefix(5))")
    }

    @Test func noChainOfEditsLeavesAMarkBroken() {
        var tally = Tally()
        MarkdownDriver.chain(cases: 260, steps: 20, into: &tally)
        print("MARKS-STAY chain:", tally)
        #expect(tally.ops > 3000)
        #expect(tally.violations == 0, "\(tally) e.g. \(tally.examples.prefix(5))")
    }
}

/// The review's random driver, ported: its document pieces, its line kinds, its op mix, its checks.
enum MarkdownDriver {
    struct Seeded {
        var state: UInt64

        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }

        mutating func int(_ count: Int) -> Int {
            count <= 0 ? 0 : Int(next() % UInt64(count))
        }

        mutating func pick<T>(_ items: [T]) -> T {
            items[int(items.count)]
        }
    }

    static let inline = [
        "word", "two words", "*em*", "_em_", "**strong**", "__strong__", "~~del~~", "`code`", "``co`de``", "```x```", "[link](http://a.b)",
        "[ref][r]", "[col][]", "<http://x.y/*z*>", "![img *a*](p_q_.png)", "\\*", "\\_", "\\[", "<span a=\"*b*\">", "*a **b** c*",
        "**a *b* c**", "_x_y", "a*b*c", "😀", "👨‍👩‍👧", "é", "e\u{301}", "שלום", "مرحبا", "🇺🇸", "x", "  ", " ", "*", "_", "`", "[", "]",
        "(", ")", "~~", "**", "a\\b",
    ]
    static let kinds = ["P", "P", "P", "H", "H2", "SET", "UL", "OL", "TASK", "Q", "QL", "QQ", "FENCE", "TABLE", "BLANK", "BLANK", "RULE", "MORE", "HTML", "DEF"]
    static let pastes = [
        "x", " ", "word", "*", "**", "`", "_", "[", "]", "(", "\\", "a\nb", "- item\n- two", "*em* x", "**b**", "[l](u)", "\r\n", "\n", "😀",
        "e\u{301}", "line\r\nnext", "> q",
    ]

    static func words(_ random: inout Seeded, small: Bool) -> String {
        let parts = (0 ..< (1 + random.int(small ? 3 : 5))).map { _ in random.pick(inline) }
        return parts.joined(separator: random.int(4) == 0 ? "" : " ")
    }

    static func document(_ random: inout Seeded, small: Bool) -> String {
        let breaks = random.pick(["\n", "\n", "\r\n", "\r"])
        var lines: [String] = []
        for _ in 0 ..< (1 + random.int(small ? 2 : 8)) {
            switch random.pick(kinds) {
            case "P": lines.append(words(&random, small: small))
            case "H": lines.append("# " + words(&random, small: small) + (random.int(3) == 0 ? " ##" : ""))
            case "H2": lines.append("### " + words(&random, small: small))
            case "SET": lines += [words(&random, small: small), random.int(2) == 0 ? "===" : "---"]
            case "UL": lines.append(random.pick(["- ", "* ", "+ ", "  - "]) + words(&random, small: small))
            case "OL": lines.append(random.pick(["1. ", "2) ", "10. "]) + words(&random, small: small))
            case "TASK": lines.append(random.pick(["- [ ] ", "- [x] ", "1. [ ] "]) + words(&random, small: small))
            case "Q": lines.append("> " + words(&random, small: small))
            case "QL": lines.append("> - " + words(&random, small: small))
            case "QQ": lines.append("> > " + words(&random, small: small))
            case "FENCE":
                let fence = random.pick(["```", "~~~", "````"])
                lines += [fence, words(&random, small: small), fence]
            case "TABLE": lines += ["| a | *b* |", "|---|---|", "| " + words(&random, small: small) + " | c |"]
            case "BLANK": lines.append("")
            case "RULE": lines.append(random.pick(["---", "***", "___"]))
            case "MORE": lines += ["- " + words(&random, small: small), "  " + words(&random, small: small)]
            case "HTML": lines += ["<div>", "*x*", "</div>"]
            default: lines.append("[r]: http://r.s \"t\"")
            }
        }
        return lines.joined(separator: breaks) + (random.int(2) == 0 ? breaks : "")
    }

    static func run(cases: Int, seed: UInt64, snap: Bool, small: Bool, into tally: inout MarkdownMarksStayTests.Tally) {
        for index in 0 ..< cases {
            var random = Seeded(state: (UInt64(index) &+ seed &* 1_000_003) &* 0x9E37_79B9_7F4A_7C15 | 1)
            let text = document(&random, small: small) as NSString
            let editor = MarkdownEditor(text: text)
            let length = text.length
            let one = random.int(length + 1), two = random.int(length + 1)
            let low = min(one, two), high = max(one, two)
            let from = NSRange(location: random.int(length + 1), length: 0)
            func caret(_ at: Int) -> NSRange {
                snap ? editor.snap(NSRange(location: at, length: 0), from: from) : NSRange(location: at, length: 0)
            }
            let span = NSRange(location: low, length: high - low)
            var typed = false
            var near = span
            let change: MarkdownChange
            switch random.int(6) {
            case 0:
                near = caret(low)
                change = editor.backspace(near)
            case 1: change = editor.backspace(span)
            case 2: change = editor.replace(span, with: "", selection: span)
            case 3:
                let words = random.pick(pastes)
                typed = words.contains(where: { "*_`[]()\\>-~#+=!<|".contains($0) })
                change = editor.replace(span, with: words, selection: span)
            case 4:
                let words = random.pick(["x", " ", "a", "😀", "\n"])
                typed = false
                let at = caret(low)
                near = at
                change = editor.replace(at, with: words, selection: at)
            default:
                let at = caret(low)
                guard at.location < length else { continue }
                near = at
                change = editor.replace(text.rangeOfComposedCharacterSequence(at: at.location), with: "", selection: at)
            }
            check(text, editor.outline, change, typed: typed, near: near, into: &tally)
        }
    }

    static func chain(cases: Int, steps: Int, into tally: inout MarkdownMarksStayTests.Tally) {
        for index in 0 ..< cases {
            var random = Seeded(state: UInt64(index) &* 0x2545_F491_4F6C_DD1D | 1)
            var text = document(&random, small: false)
            for _ in 0 ..< steps {
                let source = text as NSString
                let editor = MarkdownEditor(text: source)
                let length = source.length
                let one = random.int(length + 1), two = random.int(length + 1)
                let span = NSRange(location: min(one, two), length: max(one, two) - min(one, two))
                let caret = editor.snap(NSRange(location: span.location, length: 0), from: NSRange(location: random.int(length + 1), length: 0))
                var typed = false
                let kind = random.int(9)
                let change: MarkdownChange?
                switch kind {
                case 0: change = editor.backspace(caret)
                case 1: change = editor.replace(span, with: "", selection: span)
                case 2:
                    let words = random.pick(pastes)
                    typed = words.contains(where: { "*_`[]()\\>-~#+=!<|".contains($0) })
                    change = editor.replace(caret, with: words, selection: caret)
                case 3:
                    typed = true
                    change = editor.returnKey(caret)
                case 4: change = editor.toggle(random.pick([.bold, .italic, .code]), span)
                case 5:
                    typed = true
                    change = editor.list(random.pick([.bullets, .checklist]), caret)
                case 6:
                    typed = true
                    change = editor.style(random.pick(MarkdownStyle.allCases), caret)
                case 7:
                    let words = random.pick(pastes)
                    typed = words.contains(where: { "*_`[]()\\>-~#+=!<|".contains($0) })
                    change = editor.replace(span, with: words, selection: span)
                default: change = editor.link("http://x.y", span)
                }
                guard let change else { continue }
                let near = [1, 4, 7, 8].contains(kind) ? span : caret
                check(source, editor.outline, change, typed: typed, near: near, into: &tally)
                text = change.applied(to: text)
            }
        }
    }

    /// The review's checks of one answer against the text it was given, over the lines of the request (`near`) and one either side, as
/// the review's driver reads them.
    static func check(_ text: NSString, _ outline: MarkdownOutline, _ change: MarkdownChange, typed: Bool, near: NSRange, into tally: inout MarkdownMarksStayTests.Tally) {
        tally.ops += 1
        let after = change.applied(to: text as String) as NSString
        let fresh = MarkdownOutline(after)
        if !whole(after) {
            tally.broken += 1
            tally.examples.append("utf16 \(text.debugDescription) -> \(after.debugDescription)")
        }
        let selection = change.selection
        if selection.location < 0 || NSMaxRange(selection) > after.length {
            tally.selection += 1
            tally.examples.append("selection \(selection) \(text.debugDescription) -> \(after.debugDescription)")
            return
        }
        if selection.length == 0 {
            let marks = fresh.marks(line: fresh.line(at: selection.location), in: after)
            let escapedLead = marks.spans.contains { $0.kind == .escape && $0.open.location == selection.location }
            let inside = !escapedLead && MarkdownEditor.merged(marks.hidden).contains { $0.location < selection.location && selection.location < NSMaxRange($0) }
            let inLead = marks.lead.length > 0 && selection.location >= marks.lead.location && selection.location < NSMaxRange(marks.lead) && marks.role != .underline && marks.role != .rule
            if inside || inLead {
                tally.selection += 1
                tally.examples.append("caret in hidden \(selection) \(text.debugDescription) -> \(after.debugDescription)")
            }
        }
        guard !change.edits.isEmpty else { return }
        let first = outline.line(at: near.location), last = outline.line(at: NSMaxRange(near))
        let region = max(0, first - 1) ... min(outline.lines.count - 1, last + 1)
        let before = hidden(text, outline, region)
        let now = hidden(after, fresh, 0 ... (fresh.lines.count - 1))
        func mapped(_ unit: Int) -> Int? {
            var shift = 0
            for edit in change.edits {
                if NSMaxRange(edit.range) <= unit {
                    shift += (edit.text as NSString).length - edit.range.length
                } else if edit.range.location <= unit, unit < NSMaxRange(edit.range) {
                    return nil
                }
            }
            return unit + shift
        }
        let marksText = "*_~`[]()\\#>-+.=!<".utf16
        for unit in outline.lines[region.lowerBound].start ..< outline.lines[region.upperBound].end {
            guard let moved = mapped(unit) else { continue }
            if before.contains(unit), !now.contains(moved) {
                tally.orphaned += 1
                tally.examples.append("orphan \(text.debugDescription) -> \(after.debugDescription) @\(unit)")
                return
            }
            if !before.contains(unit), now.contains(moved), marksText.contains(text.character(at: unit)) {
                if typed {
                    tally.typedHidden += 1
                } else {
                    tally.newlyHidden += 1
                    tally.examples.append("newly hidden \(text.debugDescription) -> \(after.debugDescription) @\(unit)")
                }
                return
            }
        }
    }

    static func hidden(_ text: NSString, _ outline: MarkdownOutline, _ lines: ClosedRange<Int>) -> Set<Int> {
        var found = Set<Int>()
        for index in lines where index < outline.lines.count {
            for range in outline.marks(line: index, in: text).hidden {
                found.formUnion(range.location ..< NSMaxRange(range))
            }
        }
        return found
    }

    static func whole(_ text: NSString) -> Bool {
        var index = 0
        while index < text.length {
            let unit = text.character(at: index)
            if UTF16.isLeadSurrogate(unit) {
                guard index + 1 < text.length, UTF16.isTrailSurrogate(text.character(at: index + 1)) else { return false }
                index += 2
            } else if UTF16.isTrailSurrogate(unit) {
                return false
            } else {
                index += 1
            }
        }
        return true
    }
}
