import Foundation
import SailChat

/// What an edit of the composer's text storage does besides the edit: the marks a person types in place of a formatting button
/// become styles, a mention's words are one unit, and the `@` being typed says what to list. Pure operations on a storage and
/// offsets (UTF-16, as the text view counts them), so each is tested without a screen.
enum ComposerEditing {
    // MARK: Paragraph kinds

    /// `kind` on every character of the paragraphs `range` touches, their line breaks too.
    static func set(_ kind: ComposedText.Kind, over range: NSRange, in storage: NSMutableAttributedString) {
        let string = storage.string as NSString
        guard string.length > 0 else { return }
        let from = ComposerStyle.paragraph(of: string, at: min(range.location, string.length - 1)).whole.location
        let end = range.length == 0 ? NSMaxRange(ComposerStyle.paragraph(of: string, at: min(range.location, string.length - 1)).whole) : NSMaxRange(ComposerStyle.paragraph(of: string, at: min(NSMaxRange(range) - 1, string.length - 1)).whole)
        storage.addAttribute(ComposerStyle.kind, value: kind.boxed, range: NSRange(location: from, length: end - from))
    }

    /// The kind of the paragraph at `index`; `last` for the empty one a text ends in.
    static func kind(at index: Int, in storage: NSAttributedString, last: ComposedText.Kind) -> ComposedText.Kind {
        let string = storage.string as NSString
        if index >= string.length { return ComposerStyle.endsEmpty(string) ? last : ComposerStyle.kind(storage.attributes(at: string.length - 1, effectiveRange: nil)) }
        return ComposerStyle.kind(storage.attributes(at: ComposerStyle.paragraph(of: string, at: index).whole.location, effectiveRange: nil))
    }

    // MARK: Shorthand

    /// What a shorthand did: where the caret stands now, the kind its line is now where a block mark made one, and that the words
    /// typed next are in no style.
    struct Applied: Equatable {
        var caret: Int
        var kind: ComposedText.Kind?
    }

    /// Reads the mark just typed (`typed`, one character, standing before `caret`) as a person's shorthand for a style and, where it
    /// is one, makes the style and takes the marks out: a block mark (`- `, `1. `, `> `, three backticks) at the start of a
    /// paragraph of words makes its kind, and a mark that closes words (`**strong**`, `_stressed_`, `~~struck~~`, a backtick's code)
    /// styles them. Nil where nothing is read.
    static func shorthand(_ storage: NSMutableAttributedString, caret: Int, typed: String) -> Applied? {
        guard typed.utf16.count == 1, caret > 0, caret <= storage.length else { return nil }
        let string = storage.string as NSString
        let paragraph = ComposerStyle.paragraph(of: string, at: caret - 1)
        guard caret <= NSMaxRange(paragraph.words) else { return nil }
        let before = string.substring(with: NSRange(location: paragraph.words.location, length: caret - paragraph.words.location))
        let kind = ComposerStyle.kind(storage.attributes(at: paragraph.whole.location, effectiveRange: nil))
        guard kind != .code else { return nil }
        if kind == .paragraph, let block = ComposerShorthand.block(before) {
            storage.deleteCharacters(in: NSRange(location: paragraph.words.location, length: caret - paragraph.words.location))
            set(block, over: NSRange(location: paragraph.words.location, length: 0), in: storage)
            return Applied(caret: paragraph.words.location, kind: block)
        }
        guard let closed = ComposerShorthand.closed(before) else { return nil }
        let base = paragraph.words.location
        let words = NSRange(location: base + closed.words.lowerBound, length: closed.words.count)
        guard !touchesMention(words, in: storage) else { return nil }
        storage.deleteCharacters(in: NSRange(location: base + closed.close.lowerBound, length: closed.close.count))
        storage.deleteCharacters(in: NSRange(location: base + closed.open.lowerBound, length: closed.open.count))
        let styled = NSRange(location: base + closed.open.lowerBound, length: closed.words.count)
        switch closed.style {
        case .strong: storage.addAttribute(ComposerStyle.strong, value: true, range: styled)
        case .emphasis: storage.addAttribute(ComposerStyle.emphasis, value: true, range: styled)
        case .struck: storage.addAttribute(ComposerStyle.struck, value: true, range: styled)
        case .code: storage.addAttribute(ComposerStyle.code, value: true, range: styled)
        }
        return Applied(caret: NSMaxRange(styled), kind: nil)
    }

    // MARK: Mentions

    /// Every mention standing in `storage`, where, in order.
    static func mentions(in storage: NSAttributedString) -> [(range: NSRange, ref: MentionRef)] {
        var found: [(range: NSRange, ref: MentionRef)] = []
        storage.enumerateAttribute(ComposerStyle.mention, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let ref = value as? MentionRef { found.append((range, ref)) }
        }
        return found
    }

    static func touchesMention(_ range: NSRange, in storage: NSAttributedString) -> Bool {
        mentions(in: storage).contains { NSIntersectionRange($0.range, range).length > 0 }
    }

    /// `range` widened to take whole every mention it cuts into: deleting or replacing any of a mention's words removes all of
    /// them.
    static func widened(_ range: NSRange, over storage: NSAttributedString) -> NSRange {
        var widened = range
        for mention in mentions(in: storage) {
            let overlaps = NSIntersectionRange(mention.range, range).length > 0
            let inside = range.length == 0 && range.location > mention.range.location && range.location < NSMaxRange(mention.range)
            if overlaps || inside { widened = NSUnionRange(widened, mention.range) }
        }
        return widened
    }

    /// Whether `index` stands strictly inside a mention's words.
    static func inside(_ index: Int, of storage: NSAttributedString) -> NSRange? {
        mentions(in: storage).first { index > $0.range.location && index < NSMaxRange($0.range) }?.range
    }

    /// A mention whose words were typed into or cut (so the run holds more or less than it was put as) keeps only the words that are
    /// still exactly its own, at its start; the rest are plain words.
    static func normalizeMentions(_ storage: NSMutableAttributedString) {
        for mention in mentions(in: storage) {
            let string = storage.string as NSString
            let shown = mention.ref.shown as NSString
            let run = mention.range
            if string.substring(with: run) == mention.ref.shown { continue }
            storage.removeAttribute(ComposerStyle.mention, range: run)
            if run.length >= shown.length, string.substring(with: NSRange(location: run.location, length: shown.length)) == mention.ref.shown {
                storage.addAttribute(ComposerStyle.mention, value: mention.ref, range: NSRange(location: run.location, length: shown.length))
            } else if run.length >= shown.length, string.substring(with: NSRange(location: NSMaxRange(run) - shown.length, length: shown.length)) == mention.ref.shown {
                storage.addAttribute(ComposerStyle.mention, value: mention.ref, range: NSRange(location: NSMaxRange(run) - shown.length, length: shown.length))
            }
        }
    }

    /// The `@` being typed before `caret`: where it stands and what follows it to the caret.
    struct Query: Equatable {
        let at: Int
        let typed: String

        var range: NSRange {
            NSRange(location: at, length: (typed as NSString).length + 1)
        }
    }

    /// How far before the caret an `@` is looked for: past any member's name.
    static let reach = 60

    /// The `@` being typed before `caret` of `storage`: one that starts a word on the caret's line within ``reach``, followed by
    /// words that do not start with a space and are not in a mention already; nil where there is none.
    static func query(in storage: NSAttributedString, caret: Int) -> Query? {
        let string = storage.string as NSString
        guard caret > 0, caret <= string.length else { return nil }
        var index = caret - 1
        while index >= max(0, caret - reach) {
            let unit = string.character(at: index)
            if let scalar = Unicode.Scalar(unit), CharacterSet.newlines.contains(scalar) { return nil }
            if unit == 0x40 {
                guard startsWord(string, at: index), storage.attribute(ComposerStyle.mention, at: index, effectiveRange: nil) == nil else { return nil }
                let typed = string.substring(with: NSRange(location: index + 1, length: caret - index - 1))
                guard typed.first.map({ !$0.isWhitespace }) ?? true else { return nil }
                return Query(at: index, typed: typed)
            }
            index -= 1
        }
        return nil
    }

    /// Whether what stands at `index` starts a word: the text's start, or after a space or a mark that is not `@`.
    private static func startsWord(_ string: NSString, at index: Int) -> Bool {
        guard index > 0 else { return true }
        let before = string.substring(with: string.rangeOfComposedCharacterSequence(at: index - 1)).unicodeScalars.last
        guard let before, before != "@", before != "_", before != "-" else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(before) || CharacterSet.punctuationCharacters.contains(before) || CharacterSet.symbols.contains(before)
    }

    /// Puts the member `id`, shown as `name`, where `query` stands: `@` and the name as one mention, then a space. Returns where
    /// the caret goes (after the space).
    @discardableResult
    static func insertMention(id: String, name: String, replacing query: Query, in storage: NSMutableAttributedString) -> Int {
        let shown = MentionTokens.shown(name)
        let kind = kind(at: query.at, in: storage, last: .paragraph)
        let base: [NSAttributedString.Key: Any] = [ComposerStyle.kind: kind.boxed]
        let mention = NSMutableAttributedString(string: shown, attributes: base)
        mention.addAttribute(ComposerStyle.mention, value: MentionRef(id: id, shown: shown), range: NSRange(location: 0, length: mention.length))
        mention.append(NSAttributedString(string: " ", attributes: base))
        storage.replaceCharacters(in: query.range, with: mention)
        return query.at + mention.length
    }

    // MARK: References

    /// Puts `reference` where `query` stands: its glyph and label as one unit, then a space. Returns where the caret goes (after the
    /// space).
    @discardableResult
    static func insertReference(_ reference: ComposerReference, replacing query: Query, in storage: NSMutableAttributedString) -> Int {
        let kind = kind(at: query.at, in: storage, last: .paragraph)
        let base: [NSAttributedString.Key: Any] = [ComposerStyle.kind: kind.boxed]
        let unit = NSMutableAttributedString(attributedString: ComposerStyle.unit(reference, attributes: base))
        unit.append(NSAttributedString(string: " ", attributes: base))
        storage.replaceCharacters(in: query.range, with: unit)
        return query.at + unit.length
    }

    /// Every reference standing whole in `storage`, in order, a thing twice twice.
    static func references(in storage: NSAttributedString) -> [ComposerReference] {
        let string = storage.string as NSString
        return mentions(in: storage).compactMap { found in
            guard let reference = found.ref.reference, string.substring(with: found.range) == found.ref.shown else { return nil }
            return reference
        }
    }

    /// `storage`'s words as VoiceOver reads them: each reference its label and its kind ("Northwind Q4 board model, artifact"), no
    /// glyph's character.
    static func spoken(_ storage: NSAttributedString) -> String {
        let string = storage.string as NSString
        var out = "", from = 0
        for found in mentions(in: storage) {
            guard let reference = found.ref.reference else { continue }
            out += string.substring(with: NSRange(location: from, length: found.range.location - from))
            out += reference.spoken
            from = NSMaxRange(found.range)
        }
        out += string.substring(from: from)
        return ComposerStyle.glyphless(out)
    }
}
