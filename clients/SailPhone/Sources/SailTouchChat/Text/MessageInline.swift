import Foundation
import SailChat
import SailTouchLook
import SwiftUI

/// What a paragraph's inline runs (``InlineText``) become as text: each run in its own font, strike, underline and ground. The one
/// place a run's styles are mapped, so a paragraph, a heading, a list item and a table cell are drawn alike.
public enum MessageInline {
    /// The mono face's size inside words: a step under the body, so code reads level with the words around it.
    public static let code = Font.system(.subheadline, design: .monospaced)

    /// `runs` as one attributed string whose words are set in `base`: strong in the semibold, a mention in the medium weight
    /// (the semibold if it is strong too), stressed slanted, struck struck, code in the mono face on a well, a link underlined
    /// and tappable. No colour is set but the wells', so the words take the ink their view gives them.
    public static func attributed(_ runs: [InlineText.Run], look: Look, base: Font = .body) -> AttributedString {
        var out = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            var font = run.code ? code : base
            if run.strong {
                font = font.weight(.semibold)
            } else if run.mention {
                font = font.weight(.medium)
            }
            if run.emphasis { font = font.italic() }
            piece.font = font
            if run.struck { piece.strikethroughStyle = .single }
            if run.code || run.mention { piece.backgroundColor = Color(look.fillWellStrong) }
            if let link = run.link {
                piece.link = link
                piece.underlineStyle = .single
            }
            out += piece
        }
        return out
    }

    /// `markdown`'s inline runs with the members its tokens name, by their ids.
    public static func runs(_ markdown: String, names: [String: String]) -> [InlineText.Run] {
        let key = RunsKey(markdown: markdown, names: names)
        if let kept = cache.object(forKey: key) {
            return kept.runs
        }
        let runs = InlineText.runs(markdown, name: names.isEmpty ? nil : { names[$0] })
        cache.setObject(RunsBox(runs), forKey: key)
        return runs
    }

    /// Whether `markdown` with these names has been read and is remembered: a test asks that a row drawn again is not read again.
    static func remembers(_ markdown: String, names: [String: String]) -> Bool {
        cache.object(forKey: RunsKey(markdown: markdown, names: names)) != nil
    }

    nonisolated(unsafe) private static let cache: NSCache<RunsKey, RunsBox> = {
        let cache = NSCache<RunsKey, RunsBox>()
        cache.countLimit = 2000
        return cache
    }()
}

/// A paragraph's words with the names its mentions take: what its runs are read from.
private final class RunsKey: NSObject {
    let markdown: String
    let names: [String: String]

    init(markdown: String, names: [String: String]) {
        self.markdown = markdown
        self.names = names
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(markdown)
        hasher.combine(names)
        return hasher.finalize()
    }

    override func isEqual(_ object: Any?) -> Bool {
        (object as? RunsKey).map { $0.markdown == markdown && $0.names == names } ?? false
    }
}

private final class RunsBox {
    let runs: [InlineText.Run]

    init(_ runs: [InlineText.Run]) {
        self.runs = runs
    }
}
