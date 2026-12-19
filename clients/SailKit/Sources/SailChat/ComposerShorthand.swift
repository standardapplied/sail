import Foundation

/// What a person types in the composer in place of a formatting button, as it is typed: the marks that start a block at a line's
/// start (``block(_:)``) and the marks that close styled words (``closed(_:)``). The composer asks as each mark is typed, makes the
/// style and takes the marks out; one undo puts the marks back as they were typed. Positions are UTF-16 offsets, as the text view
/// counts them.
public enum ComposerShorthand {
    /// The kind a paragraph becomes once what is typed from its start to the caret is `typed`: `- ` or `* ` a bulleted item,
    /// `1. ` a numbered one, `> ` a quote, three backticks a code block; nil for anything else.
    public static func block(_ typed: String) -> ComposedText.Kind? {
        switch typed {
        case "- ", "* ": .bullet
        case "1. ": .numbered
        case "> ": .quote
        case "```": .code
        default: nil
        }
    }

    /// A style of words inside a line.
    public enum Style: Equatable, Sendable {
        case strong, emphasis, struck, code
    }

    /// Words a mark just closed: their style, and where the mark opens and closes them in the line.
    public struct Closed: Equatable, Sendable {
        public let style: Style
        public let open: Range<Int>, close: Range<Int>

        /// The words between the marks.
        public var words: Range<Int> {
            open.upperBound ..< close.lowerBound
        }
    }

    /// The words the mark `line` ends with closes, `line` being a line from its start to the caret: `**strong**`, `*stressed*` or
    /// `_stressed_`, `~~struck~~` and a backtick's code. The mark must open at a word's start (never inside a word, so `2*3*` and
    /// `file_name_` stand), stand alone (`**a*` closes nothing), and hold words that neither start nor end with a space and hold
    /// no such mark; code holds anything but a backtick. Nil where the line's end closes nothing.
    public static func closed(_ line: String) -> Closed? {
        let units = Array(line.utf16)
        for (mark, style) in marks where ends(units, with: mark) {
            return closed(units, mark: mark, style: style)
        }
        return nil
    }

    /// The marks, a longer one before the shorter it ends with.
    private static let marks: [([UInt16], Style)] = [
        (Array("**".utf16), .strong), (Array("~~".utf16), .struck), (Array("`".utf16), .code), (Array("*".utf16), .emphasis), (Array("_".utf16), .emphasis),
    ]

    private static func ends(_ units: [UInt16], with mark: [UInt16]) -> Bool {
        units.count >= mark.count && Array(units[(units.count - mark.count)...]) == mark
    }

    private static func closed(_ units: [UInt16], mark: [UInt16], style: Style) -> Closed? {
        guard let sign = mark.first else { return nil }
        let close = units.count - mark.count ..< units.count
        guard let last = units[..<close.lowerBound].lastIndex(of: sign) else { return nil }
        let open = last - (mark.count - 1) ..< last + 1
        guard open.lowerBound >= 0, Array(units[open]) == mark, open.upperBound < close.lowerBound else { return nil }
        let before = open.lowerBound > 0 ? units[open.lowerBound - 1] : nil
        guard before != sign, before.map({ !wordly($0) }) ?? true else { return nil }
        if style != .code {
            guard !space(units[open.upperBound]), !space(units[close.lowerBound - 1]) else { return nil }
        }
        return Closed(style: style, open: open, close: close)
    }

    private static func character(_ unit: UInt16) -> Character? {
        Unicode.Scalar(unit).map(Character.init)
    }

    private static func space(_ unit: UInt16) -> Bool {
        character(unit)?.isWhitespace ?? false
    }

    private static func wordly(_ unit: UInt16) -> Bool {
        character(unit).map { $0.isLetter || $0.isNumber } ?? false
    }
}
