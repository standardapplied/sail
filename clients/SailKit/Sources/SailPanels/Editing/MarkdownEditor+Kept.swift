import Foundation

/// The post-condition every answer of the rich editor meets (second review, 26 Dec): after the change, every mark that was hidden
/// and whose characters survive is still read as a mark, and no visible mark character of the text before becomes a hidden one
/// (but where the person typed marks: shorthand pairs on purpose). Where a change would break that, it is repaired in a fixed
/// order: a run's spaces moved outside its marks so the marks hug its words (a space typed at a run's edge goes outside it); an
/// underscore run that cannot hug (a letter beside it) switched to stars; a run left with no words taken whole; a line's lead,
/// underline or rule pulled into words given its line break back; a mark that still cannot read as one taken away (its words
/// stay); a visible mark character that would be read as a mark escaped; a typed mark that would break an old one escaped. A
/// change that still fails is not answered: nothing changes.
extension MarkdownEditor {
    /// The largest window of text the post-condition reads; an edit in a block longer than this (a minified file's one line) is
    /// answered as it is.
    static let keptWindow = 262_144
    /// How many repairs one answer may take (each takes one: an escape, a move, a switch) before it is not answered.
    static let keptRepairs = 64

    /// `change` as it may be answered: read over the blocks it touches and the ones either side, held to the post-condition over the
    /// lines its edits and the edit `asked` for (a Backspace's caret line, whose break a blank line's removal may leave) span (so a line it does not span is never repaired: a table, fence or underline that forms or dissolves leaves
    /// its other lines as they are, read again as what they now are), repaired where it breaks a mark, its selection out of any hidden
    /// mark; or no change where no repair holds inside those lines. `typed` says the change put in marks the person
    /// typed, which may pair with old ones.
    func kept(_ change: MarkdownChange, typed: Bool = false, act: Bool = false, asked: MarkdownEdit? = nil) -> MarkdownChange {
        guard !change.edits.isEmpty else { return MarkdownChange(edits: [], selection: within(change.selection)) }
        let rested = within(NSRange(location: change.edits.map(\.range.location).min() ?? change.selection.location, length: 0))
        let spanning = change.edits + (asked.map { [$0] } ?? [])
        let window = keptWindow(spanning)
        guard window.length <= Self.keptWindow else { return change }
        var draft = KeptDraft(text, window: window, change: change, act: act)
        draft.checked = keptChecked(spanning, window: window)
        draft.holdOutside()
        let top = window.location == 0
        let before = KeptReading(draft.old, top: top)
        for _ in 0 ..< Self.keptRepairs {
            let now = KeptReading(draft.units, top: top)
            let broken = before.broken(against: now, draft: draft, typed: typed)
            guard !broken.isEmpty else { return draft.change(window: window, reading: now) }
            var trial = draft
            guard trial.repair(broken, before: before, breaks: lineBreak), trial.keepsOutside(draft) else { break }
            draft = trial
        }
        return MarkdownChange(edits: [], selection: rested)
    }

    /// The words of a window of whole lines as an edit the editor did not answer (an input method's, dictation's) left them, held
    /// to the post-condition against `old`, the same window before the edit: nil where they hold it; else the window's words
    /// repaired, or `old` itself where no repair holds (the edit is undone). `top` says the window is the file's start.
    public static func reconciled(old: String, new: String, top: Bool, lineBreak: String) -> String? {
        var draft = KeptDraft(old: Array(old.utf16), new: Array(new.utf16))
        let before = KeptReading(draft.old, top: top)
        let typed = draft.units.indices.contains { draft.typed[$0] && "*_`[]()\\>-~#+=!<|".utf16.contains(draft.units[$0]) }
        for _ in 0 ..< keptRepairs {
            let now = KeptReading(draft.units, top: top)
            let broken = before.broken(against: now, draft: draft, typed: typed)
            guard !broken.isEmpty else { return draft.units == Array(new.utf16) ? nil : String(decoding: draft.units, as: UTF16.self) }
            guard draft.repair(broken, before: before, breaks: lineBreak) else { break }
        }
        return old
    }

    /// A selection inside the text as it is, on whole characters, a collapsed caret out of any hidden mark.
    private func within(_ selection: NSRange) -> NSRange {
        let location = min(max(0, selection.location), text.length)
        let inside = whole(NSRange(location: location, length: max(0, min(selection.length, text.length - location))))
        return inside.length == 0 ? snap(inside, from: inside) : inside
    }

    /// The units of the window whose marks the post-condition holds and its repairs may touch: the lines the edits span (a deleted line
    /// break spans the line it joins; words put in at a line's end stay on it, a Return's new line among them).
    private func keptChecked(_ edits: [MarkdownEdit], window: NSRange) -> Range<Int> {
        let first = edits.map { outline.line(at: $0.range.location) }.min() ?? 0
        let last = edits.map(spannedLast).max() ?? 0
        return (outline.lines[first].start - window.location) ..< (outline.lines[last].next - window.location)
    }

    /// The last line `edit` spans: the line its end stands on, but for whole lines taken with their breaks (and nothing, or whole
    /// lines, put in their place), which join no line: the line after them stays as it is.
    private func spannedLast(_ edit: MarkdownEdit) -> Int {
        let high = NSMaxRange(edit.range)
        let line = outline.line(at: high)
        guard edit.range.length > 0, line > 0, outline.lines[line].start == high, edit.text.isEmpty || edit.text.hasSuffix("\n") || edit.text.hasSuffix("\r"),
              outline.lines[outline.line(at: edit.range.location)].start == edit.range.location
        else { return line }
        return line - 1
    }

    /// The lines the post-condition reads for `edits`: their blocks and one either side, from a block read with no list item before
    /// it, so the window reads as the whole file would.
    private func keptWindow(_ edits: [MarkdownEdit]) -> NSRange {
        let low = edits.map(\.range.location).min() ?? 0
        let high = edits.map { NSMaxRange($0.range) }.max() ?? 0
        var first = max(0, outline.block(atLine: outline.line(at: low)) - 1)
        while first > 0, outline.blocks[first].afterItem { first -= 1 }
        let last = min(outline.blocks.count - 1, outline.block(atLine: outline.line(at: high)) + 1)
        let start = outline.lines[outline.blocks[first].lines.lowerBound].start
        let end = outline.lines[outline.blocks[last].lines.upperBound - 1].next
        return NSRange(location: start, length: end - start)
    }
}

/// The text of a window as a change leaves it, each unit with where it stood before (or none for a unit put in), the caret with it.
struct KeptDraft {
    let old: [UInt16]
    var units: [UInt16]
    /// Each unit's place in `old`, or -1 for one put in.
    var origin: [Int]
    /// Whether a unit put in was typed by the person (not put in by a repair).
    var typed: [Bool]
    var caret: Int
    var length: Int
    /// The units of `old` whose marks are held, the only ones a repair may touch.
    var checked: Range<Int> = 0 ..< 0
    /// How many units at the draft's start and end stand outside `checked`: no repair changes them, nor puts a unit in beside them
    /// on their lines.
    var head = 0
    var tail = 0

    init(_ text: NSString, window: NSRange, change: MarkdownChange, act: Bool) {
        var old = [UInt16](repeating: 0, count: window.length)
        old.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress, window.length > 0 { text.getCharacters(base, range: window) }
        }
        self.old = old
        var units: [UInt16] = [], origin: [Int] = [], typed: [Bool] = []
        var at = 0
        for edit in change.edits {
            let start = edit.range.location - window.location
            while at < start {
                units.append(old[at])
                origin.append(at)
                typed.append(false)
                at += 1
            }
            for unit in edit.text.utf16 {
                units.append(unit)
                origin.append(-1)
                typed.append(!act)
            }
            at = start + edit.range.length
        }
        while at < old.count {
            units.append(old[at])
            origin.append(at)
            typed.append(false)
            at += 1
        }
        self.units = units
        self.origin = origin
        self.typed = typed
        caret = change.selection.location - window.location
        length = change.selection.length
    }

    /// The draft of an edit known only by its words before and after: the units both share at the start and the end kept, the rest
    /// put in (as typed).
    init(old: [UInt16], new: [UInt16]) {
        self.old = old
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        units = new
        origin = new.indices.map { (index: Int) -> Int in
            if index < head { return index }
            if index >= new.count - tail { return old.count - (new.count - index) }
            return -1
        }
        typed = new.indices.map { $0 >= head && $0 < new.count - tail }
        caret = new.count - tail
        length = 0
        checked = 0 ..< old.count
    }

    /// Notes the units outside `checked` as the change leaves them, which no repair may touch.
    mutating func holdOutside() {
        head = 0
        while head < units.count, origin[head] >= 0, origin[head] < checked.lowerBound { head += 1 }
        tail = 0
        while tail < units.count - head, origin[units.count - 1 - tail] >= checked.upperBound { tail += 1 }
    }

    /// Whether this draft, a repair of `draft`, leaves the units outside `checked` as `draft` had them: the same units at the start
    /// and the end, nothing put in at the start of the line after.
    func keepsOutside(_ draft: KeptDraft) -> Bool {
        guard units.count >= head + tail, Array(units[0 ..< head]) == Array(draft.units[0 ..< head]),
              Array(units.suffix(tail)) == Array(draft.units.suffix(tail)), Array(origin.suffix(tail)) == Array(draft.origin.suffix(tail))
        else { return false }
        guard tail > 0, draft.units.count > tail else { return true }
        func breaks(_ unit: UInt16) -> Bool {
            unit == 10 || unit == 13
        }
        return units.count > tail && breaks(units[units.count - tail - 1]) == breaks(draft.units[draft.units.count - tail - 1])
    }

    /// Where a unit of `old` stands now, if it survives.
    func now(_ old: Int) -> Int? {
        origin.firstIndex(of: old)
    }

    /// Where each unit of `old` stands now, -1 for one taken.
    func positions() -> [Int] {
        var at = [Int](repeating: -1, count: old.count)
        for (index, source) in origin.enumerated() where source >= 0 {
            at[source] = index
        }
        return at
    }

    mutating func insert(_ new: [UInt16], at index: Int) {
        units.insert(contentsOf: new, at: index)
        origin.insert(contentsOf: Array(repeating: -1, count: new.count), at: index)
        typed.insert(contentsOf: Array(repeating: false, count: new.count), at: index)
        if caret >= index { caret += new.count }
    }

    mutating func remove(_ range: Range<Int>) {
        units.removeSubrange(range)
        origin.removeSubrange(range)
        typed.removeSubrange(range)
        if caret > range.lowerBound { caret = max(range.lowerBound, caret - range.count) }
    }

    /// The change that makes this window of the text: the old window's units replaced where they differ, the caret out of any
    /// hidden mark.
    func change(window: NSRange, reading: KeptReading) -> MarkdownChange {
        var head = 0
        while head < old.count, head < units.count, origin[head] == head, units[head] == old[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < units.count - head, origin[units.count - 1 - tail] == old.count - 1 - tail, units[units.count - 1 - tail] == old[old.count - 1 - tail] { tail += 1 }
        if units == old { return MarkdownChange(edits: [], selection: NSRange(location: window.location + reading.rest(max(0, min(caret, units.count))), length: 0)) }
        let replaced = NSRange(location: window.location + head, length: old.count - head - tail)
        let words = String(decoding: units[head ..< (units.count - tail)], as: UTF16.self)
        let caret = reading.rest(max(0, min(self.caret, units.count)))
        let selection = NSRange(location: window.location + caret, length: min(length, max(0, units.count - caret)))
        guard replaced.length > 0 || !words.isEmpty else { return MarkdownChange(edits: [], selection: selection) }
        return MarkdownChange(edits: [MarkdownEdit(range: replaced, text: words)], selection: selection)
    }

    /// Repairs `broken`, in the fixed order; false where nothing could be repaired.
    mutating func repair(_ broken: [KeptReading.Broken], before: KeptReading, breaks: String) -> Bool {
        let typedMark = broken.contains { if case let .typed(at) = $0 { return at >= 0 } else { return false } }
        for fault in broken {
            switch fault {
            case let .run(mark):
                if hug(mark) || switchUnderscore(mark) || takeEmpty(mark) || splitAtBreaks(mark) { return true }
                if typedMark || touchesAnother(mark, before: before) { return false }
                if dropRun(mark) { return true }
            case let .lead(start):
                if let at = now(start), at > 0, units[at - 1] != 10, units[at - 1] != 13 {
                    insert(Array(breaks.utf16), at: at)
                    return true
                }
            case let .shown(at):
                insert([MarkdownLineScan.backslash], at: at)
                return true
            case let .typed(at):
                guard at >= 0 else { continue }
                insert([MarkdownLineScan.backslash], at: at)
                return true
            }
        }
        return false
    }

    /// The run's spaces moved outside its marks, so its marks hug its words.
    private mutating func hug(_ mark: KeptReading.Mark) -> Bool {
        guard let (open, close) = surviving(mark), open.upperBound <= close.lowerBound else { return false }
        var start = open.upperBound, end = close.lowerBound
        while start < end, MarkdownInline.isSpace(units[start]) { start += 1 }
        while end > start, MarkdownInline.isSpace(units[end - 1]) { end -= 1 }
        guard start > open.upperBound || end < close.lowerBound, start < end else { return false }
        let trailing = Array(units[end ..< close.lowerBound])
        let caretInTrailing = caret >= end && caret <= close.lowerBound && !trailing.isEmpty
        if !trailing.isEmpty {
            remove(end ..< close.lowerBound)
            let after = end + close.count
            insert(trailing, at: after)
            if caretInTrailing { caret = after + trailing.count }
        }
        let leading = Array(units[open.upperBound ..< start])
        if !leading.isEmpty {
            let caretInLeading = caret >= open.upperBound && caret <= start
            remove(open.upperBound ..< start)
            insert(leading, at: open.lowerBound)
            if caretInLeading { caret = open.lowerBound + leading.count }
        }
        return true
    }

    /// An underscore run whose marks cannot hug (a letter or a digit beside them) written with stars.
    private mutating func switchUnderscore(_ mark: KeptReading.Mark) -> Bool {
        guard let (open, close) = surviving(mark), open.allSatisfy({ units[$0] == MarkdownLineScan.under }), close.allSatisfy({ units[$0] == MarkdownLineScan.under }) else { return false }
        for index in Array(open) + Array(close) {
            units[index] = MarkdownLineScan.star
        }
        return true
    }

    /// A run whose words now hold a line break (words typed or pasted into it): closed before the break and opened again after it,
    /// each line's half a run of its own, as Return splits one.
    private mutating func splitAtBreaks(_ mark: KeptReading.Mark) -> Bool {
        guard let (open, close) = surviving(mark), open.upperBound <= close.lowerBound else { return false }
        guard let first = (open.upperBound ..< close.lowerBound).first(where: { units[$0] == 10 || units[$0] == 13 }) else { return false }
        var last = first
        while last + 1 < close.lowerBound, units[last + 1] == 10 || units[last + 1] == 13 { last += 1 }
        let opening = Array(units[open]), closing = Array(units[close])
        insert(opening, at: last + 1)
        insert(closing, at: first)
        return true
    }

    /// A run left with no words (or only spaces) taken whole, its spaces kept.
    private mutating func takeEmpty(_ mark: KeptReading.Mark) -> Bool {
        guard let (open, close) = surviving(mark), open.upperBound <= close.lowerBound else { return false }
        guard units[open.upperBound ..< close.lowerBound].allSatisfy({ MarkdownInline.isSpace($0) }) else { return false }
        remove(close)
        remove(open)
        return true
    }

    /// Whether one of the run's marks now touches a mark of another run (two runs run together, `~~a~~~~b~~`): the separating
    /// character is kept instead (the change is not made).
    private func touchesAnother(_ mark: KeptReading.Mark, before: KeptReading) -> Bool {
        let others = Set(before.runs.filter { $0 != mark }.flatMap { Array($0.open) + Array($0.close) })
        for old in Array(mark.open) + Array(mark.close) {
            guard let at = now(old) else { continue }
            for side in [at - 1, at + 1] where side >= 0 && side < units.count && origin[side] >= 0 && others.contains(origin[side]) && !mark.open.contains(origin[side]) && !mark.close.contains(origin[side]) {
                return true
            }
        }
        return false
    }

    /// A run whose marks still cannot read as marks: they are taken away, its words stay.
    private mutating func dropRun(_ mark: KeptReading.Mark) -> Bool {
        let survivors = (Array(mark.open) + Array(mark.close)).compactMap { now($0) }.sorted(by: >)
        guard !survivors.isEmpty else { return false }
        for index in survivors {
            remove(index ..< index + 1)
        }
        return true
    }

    /// Where a run's opening and closing marks stand now, where both survive whole and in one piece.
    private func surviving(_ mark: KeptReading.Mark) -> (Range<Int>, Range<Int>)? {
        guard !mark.open.isEmpty, !mark.close.isEmpty, let open = now(mark.open.lowerBound), let close = now(mark.close.lowerBound) else { return nil }
        let openEnd = open + mark.open.count, closeEnd = close + mark.close.count
        guard openEnd <= units.count, closeEnd <= units.count else { return nil }
        guard (open ..< openEnd).enumerated().allSatisfy({ origin[$1] == mark.open.lowerBound + $0 }),
              (close ..< closeEnd).enumerated().allSatisfy({ origin[$1] == mark.close.lowerBound + $0 })
        else { return nil }
        return (open ..< openEnd, close ..< closeEnd)
    }
}

/// How a window of text reads: which units are hidden marks, and the marks as runs (an inline run's two marks, an escape, a line's
/// lead, closing hashes, underline or rule).
struct KeptReading {
    struct Mark: Equatable {
        let open: Range<Int>
        let close: Range<Int>
    }

    enum Broken: Equatable {
        /// An inline run (or escape) of before, one of whose marks reads no longer as one.
        case run(Mark)
        /// A line's lead, closing hashes, underline or rule of before, starting at that unit of before, read as words now.
        case lead(Int)
        /// A visible mark character of before, now at this unit, read as a mark.
        case shown(Int)
        /// A mark the person typed, now at this unit, that breaks an old mark (-1 where none can be found).
        case typed(Int)
    }

    let hidden: Set<Int>
    let runs: [Mark]
    let leads: [Range<Int>]
    private let carets: [Range<Int>]

    /// The reading of `units`; where they are not the file's `top`, read after a blank line, so front matter (which only the file's
    /// first line opens) is not read in a window's first line.
    init(_ units: [UInt16], top: Bool) {
        let lead = top ? 0 : 1
        let text = ((top ? "" : "\n") + String(decoding: units, as: UTF16.self)) as NSString
        let outline = MarkdownOutline(text)
        var hidden = Set<Int>(), runs: [Mark] = [], leads: [Range<Int>] = [], carets: [Range<Int>] = []
        func back(_ range: NSRange) -> NSRange {
            NSRange(location: range.location - lead, length: range.length)
        }
        for index in outline.lines.indices.dropFirst(lead) {
            let read = outline.marks(line: index, in: text)
            let marks = MarkdownLineMarks(
                role: read.role, line: MarkdownOutline.Line(start: read.line.start - lead, end: read.line.end - lead, next: read.line.next - lead),
                lead: back(read.lead), tail: back(read.tail), words: back(read.words), item: read.item,
                spans: read.spans.map { MarkdownSpan(kind: $0.kind, open: back($0.open), close: back($0.close), words: back($0.words), address: $0.address.map(back), target: $0.target.map(back)) },
                hidden: read.hidden.map(back)
            )
            for range in marks.hidden {
                hidden.formUnion(range.location ..< NSMaxRange(range))
            }
            for span in marks.spans {
                runs.append(Mark(open: span.open.location ..< NSMaxRange(span.open), close: span.close.location ..< NSMaxRange(span.close)))
            }
            for range in [marks.lead, marks.tail] where range.length > 0 && marks.hidden.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
                leads.append(range.location ..< NSMaxRange(range))
            }
            let leadEnd = NSMaxRange(marks.lead)
            let escapes = Set(marks.spans.filter { $0.kind == .escape }.map(\.open.location))
            if marks.lead.length > 0, marks.role != .underline, marks.role != .rule { carets.append(marks.lead.location ..< leadEnd) }
            for range in MarkdownEditor.merged(marks.hidden) where range.length > 1 {
                var from = range.location + 1
                for stop in escapes.sorted() where stop >= from && stop < NSMaxRange(range) {
                    if stop > from { carets.append(from ..< stop) }
                    from = stop + 1
                }
                if from < NSMaxRange(range) { carets.append(from ..< NSMaxRange(range)) }
            }
        }
        self.hidden = hidden
        self.runs = runs
        self.leads = leads
        self.carets = carets
    }

    /// Where a caret at `at` rests: out of a hidden lead to its end, out of a hidden mark to its end.
    func rest(_ at: Int) -> Int {
        var place = at
        for _ in 0 ..< 4 {
            guard let range = carets.first(where: { $0.contains(place) }) else { break }
            place = range.upperBound
        }
        return place
    }

    /// What `now` breaks of this reading, for the marks of before within `draft`'s checked units.
    func broken(against now: KeptReading, draft: KeptDraft, typed: Bool) -> [Broken] {
        let at = draft.positions()
        func lost(_ old: Int) -> Bool {
            at[old] >= 0 && !now.hidden.contains(at[old])
        }
        var found: [Broken] = []
        for mark in runs where draft.checked.contains(mark.open.lowerBound) {
            if mark.open.contains(where: lost) || mark.close.contains(where: lost) { found.append(.run(mark)) }
        }
        for lead in leads where draft.checked.contains(lead.lowerBound) {
            if lead.contains(where: lost) { found.append(.lead(lead.lowerBound)) }
        }
        let marksText = "*_~`[]()\\#>-+.=!<".utf16
        if !found.isEmpty {
            let typedMark = draft.typed.indices.first { (index: Int) -> Bool in
                draft.typed[index] && marksText.contains(draft.units[index]) && (index == 0 || draft.units[index - 1] != MarkdownLineScan.backslash)
            }
            if let typedMark { return [.typed(typedMark)] + found }
            return found
        }
        guard !typed else { return [] }
        for old in draft.checked where old < draft.old.count && at[old] >= 0 && !hidden.contains(old) && now.hidden.contains(at[old]) && marksText.contains(draft.old[old]) {
            return [.shown(at[old])]
        }
        return []
    }
}
