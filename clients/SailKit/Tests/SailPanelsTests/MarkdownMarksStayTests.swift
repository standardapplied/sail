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
///   place to type before an escaped character at the edge of other hidden marks); the text stays whole UTF-16;
/// - every line the edit does not span (the request's lines, with the line a deleted line break joins) is byte for byte as it was,
///   a whole line still (third review: a table or a fence dissolving leaves its other lines alone).
/// The first two are held over the lines the edit spans.
@Suite struct MarkdownMarksStayTests {
    struct Tally: CustomStringConvertible {
        var ops = 0
        var orphaned = 0
        var newlyHidden = 0
        var typedHidden = 0
        var selection = 0
        var broken = 0
        var outside = 0
        var examples: [String] = []

        var violations: Int {
            orphaned + newlyHidden + selection + broken + outside
        }

        var description: String {
            "ops \(ops) orphaned \(orphaned) newly hidden \(newlyHidden) selection \(selection) utf16 \(broken) other lines changed \(outside) (typed-mark shorthand pairs \(typedHidden))"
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
            var joins = 0
            var replaced = ""
            let change: MarkdownChange
            switch random.int(6) {
            case 0:
                let at = caret(low)
                near = at
                joins = joining(text, editor.outline, at, back: true)
                change = editor.backspace(at)
            case 1:
                joins = joining(text, editor.outline, span, back: true)
                change = editor.backspace(span)
            case 2: change = editor.replace(span, with: "", selection: span)
            case 3:
                let words = random.pick(pastes)
                typed = words.contains(where: { "*_`[]()\\>-~#+=!<|".contains($0) })
                replaced = words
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
                joins = joining(text, editor.outline, at, back: false)
                change = editor.replace(text.rangeOfComposedCharacterSequence(at: at.location), with: "", selection: at)
            }
            check(text, editor.outline, change, typed: typed, near: near, joins: joins, words: replaced, into: &tally)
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
                    let words = random.pick(pastes.filter { !$0.hasSuffix("\n") && !$0.hasSuffix("\r") })
                    typed = words.contains(where: { "*_`[]()\\>-~#+=!<|".contains($0) })
                    change = editor.replace(span, with: words, selection: span)
                default: change = editor.link("http://x.y", span)
                }
                guard let change else { continue }
                let near = [1, 4, 7, 8].contains(kind) ? span : caret
                var block: ClosedRange<Int>?
                if kind == 5 || kind == 6 {
                    let lines = editor.outline.blocks[editor.outline.block(atLine: editor.outline.line(at: caret.location))].lines
                    block = lines.lowerBound ... (lines.upperBound - 1)
                }
                check(source, editor.outline, change, typed: typed, near: near, joins: kind == 0 ? joining(source, editor.outline, caret, back: true) : 0, words: kind == 7 ? "x" : "", block: block, into: &tally)
                text = change.applied(to: text)
            }
        }
    }

    /// Whether a Backspace (`back`) or a forward delete at a caret (on whole characters) joins its line with the one before (-1) or
    /// after (1): only hidden marks between the caret and the line's start (Backspace) or end (delete).
    static func joining(_ text: NSString, _ outline: MarkdownOutline, _ caret: NSRange, back: Bool) -> Int {
        guard caret.length == 0 else { return 0 }
        if back {
            guard caret.location > 0 else { return 0 }
            let at = caret.location < text.length ? text.rangeOfComposedCharacterSequence(at: caret.location).location : caret.location
            let marks = outline.marks(line: outline.line(at: at), in: text)
            return hidden(text, marks, from: marks.line.start, to: at) ? -1 : 0
        }
        guard caret.location < text.length else { return 0 }
        let at = text.rangeOfComposedCharacterSequence(at: caret.location).location
        let marks = outline.marks(line: outline.line(at: at), in: text)
        return hidden(text, marks, from: at, to: marks.line.end) ? 1 : 0
    }

    /// Whether every unit from `start` to `end` of a line is hidden (a Backspace or a delete over only hidden marks reaches the line
    /// break beyond them).
    static func hidden(_ text: NSString, _ marks: MarkdownLineMarks, from start: Int, to end: Int) -> Bool {
        (start ..< max(start, end)).allSatisfy { unit in marks.hidden.contains { $0.location <= unit && unit < NSMaxRange($0) } }
    }

    /// The review's checks of one answer against the text it was given, over the lines the request (`near`) spans: a selection's
    /// lines (whole lines taken with their breaks join no line after them), an act's block, and for a Backspace (`joins` -1) or a
    /// forward delete (1) at a caret the line it joins.
    static func check(
        _ text: NSString, _ outline: MarkdownOutline, _ change: MarkdownChange, typed: Bool, near: NSRange, joins: Int = 0, words: String = "", block: ClosedRange<Int>? = nil,
        into tally: inout MarkdownMarksStayTests.Tally
    ) {
        tally.ops += 1
        let after = change.applied(to: text as String) as NSString
        let fresh = MarkdownOutline(after)
        if !whole(after) {
            tally.broken += 1
            tally.examples.append("utf16 \((text as String).debugDescription) -> \((after as String).debugDescription)")
        }
        let selection = change.selection
        if selection.location < 0 || NSMaxRange(selection) > after.length {
            tally.selection += 1
            tally.examples.append("selection \(selection) \((text as String).debugDescription) -> \((after as String).debugDescription)")
            return
        }
        if selection.length == 0 {
            let marks = fresh.marks(line: fresh.line(at: selection.location), in: after)
            let escapedLead = marks.spans.contains { $0.kind == .escape && $0.open.location == selection.location }
            let inside = !escapedLead && MarkdownEditor.merged(marks.hidden).contains { $0.location < selection.location && selection.location < NSMaxRange($0) }
            let inLead = marks.lead.length > 0 && selection.location >= marks.lead.location && selection.location < NSMaxRange(marks.lead) && marks.role != .underline && marks.role != .rule
            if inside || inLead {
                tally.selection += 1
                tally.examples.append("caret in hidden \(selection) \((text as String).debugDescription) -> \((after as String).debugDescription)")
            }
        }
        guard !change.edits.isEmpty else { return }
        var first = outline.line(at: near.location), last = outline.line(at: NSMaxRange(near))
        if near.length > 0, words.isEmpty, last > first, outline.lines[last].start == NSMaxRange(near), outline.lines[first].start == near.location { last -= 1 }
        if joins < 0 { first = max(0, first - 1) }
        if joins > 0 { last = min(outline.lines.count - 1, last + 1) }
        let region = first ... last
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
        let allowed = block.map { min($0.lowerBound, first) ... max($0.upperBound, last) } ?? region
        for index in outline.lines.indices where !allowed.contains(index) {
            let line = outline.lines[index]
            guard let start = mapped(line.start), let end = line.end > line.start ? mapped(line.end - 1).map({ $0 + 1 }) : start,
                  end - start == line.end - line.start,
                  after.substring(with: NSRange(location: start, length: end - start)) == text.substring(with: NSRange(location: line.start, length: line.end - line.start)),
                  start == 0 || breaks(after.character(at: start - 1)), end == after.length || breaks(after.character(at: end))
            else {
                tally.outside += 1
                tally.examples.append("other line \(index) near \(near) \(change.edits.map { "\($0.range)=\($0.text.debugDescription)" }) \((text as String).debugDescription) -> \((after as String).debugDescription)")
                return
            }
        }
        let marksText = "*_~`[]()\\#>-+.=!<".utf16
        for unit in outline.lines[region.lowerBound].start ..< outline.lines[region.upperBound].end {
            guard let moved = mapped(unit) else { continue }
            if before.contains(unit), !now.contains(moved) {
                tally.orphaned += 1
                tally.examples.append("orphan near \(near) \(change.edits.map { "\($0.range)=\($0.text.debugDescription)" }) \((text as String).debugDescription) -> \((after as String).debugDescription) @\(unit)")
                return
            }
            if !before.contains(unit), now.contains(moved), marksText.contains(text.character(at: unit)) {
                if typed {
                    tally.typedHidden += 1
                } else {
                    tally.newlyHidden += 1
                    tally.examples.append("newly hidden near \(near) \(change.edits.map { "\($0.range)=\($0.text.debugDescription)" }) \((text as String).debugDescription) -> \((after as String).debugDescription) @\(unit)")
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

    static func breaks(_ unit: unichar) -> Bool {
        unit == 10 || unit == 13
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
