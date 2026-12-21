import SailChat
import SailTouchLook
import SwiftUI
import UIKit

/// The attribute that marks words standing in a well in a message: inline code and a mention.
let messageWell = NSAttributedString.Key("SailMessageWell")

/// A paragraph's runs as UIKit draws them: the same styles as ``MessageInline``, with the wells marked for ``WellLayoutManager`` to
/// draw as rounded grounds, which SwiftUI's `Text` cannot.
enum RichInline {
    /// `runs` in `style`, ink `ink`, `strong` all semibold; `cursor` the alpha of a block cursor after the last word, nil for none.
    @MainActor
    static func attributed(_ runs: [InlineText.Run], look: Look, style: UIFont.TextStyle, strong: Bool, quiet: Bool, cursor: Double?, traits: UITraitCollection) -> NSAttributedString {
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        let codeSize = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).pointSize
        let ink = UIColor(quiet ? look.textSecondary : look.text)
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = 3
        let out = NSMutableAttributedString()
        func font(_ run: InlineText.Run) -> UIFont {
            if run.code {
                return UIFont.monospacedSystemFont(ofSize: codeSize, weight: run.strong || strong ? .semibold : .regular)
            }
            let weight: UIFont.Weight = run.strong || strong ? .semibold : run.mention ? .medium : .regular
            var made = UIFont.systemFont(ofSize: base.pointSize, weight: weight)
            if run.emphasis, let slanted = made.fontDescriptor.withSymbolicTraits(.traitItalic) { made = UIFont(descriptor: slanted, size: base.pointSize) }
            return made
        }
        for run in runs {
            var attributes: [NSAttributedString.Key: Any] = [.font: font(run), .foregroundColor: ink, .paragraphStyle: lines]
            if run.struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if run.code || run.mention { attributes[messageWell] = true }
            if let link = run.link {
                attributes[.link] = link
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        if let cursor {
            out.append(NSAttributedString(string: "\u{258D}", attributes: [.font: base, .foregroundColor: UIColor(look.textTertiary).withAlphaComponent(cursor), .paragraphStyle: lines]))
        }
        return out
    }
}

/// A text view that shows a paragraph: selectable, links that open, no editing, no scrolling, its wells drawn by the shared layout
/// manager, and as tall as its words are at the width it is given.
@MainActor
final class RichTextView: UITextView {
    let layout = WellLayoutManager()

    init() {
        let storage = NSTextStorage()
        let container = NSTextContainer(size: .zero)
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.wellKeys = [messageWell]
        super.init(frame: .zero, textContainer: container)
        backgroundColor = .clear
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        textContainerInset = .zero
        dataDetectorTypes = []
        linkTextAttributes = [:]
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }
}

/// A paragraph with words in a well, drawn by TextKit so the wells are rounded, with the same selection and links as any text.
struct RichParagraph: UIViewRepresentable {
    let runs: [InlineText.Run]
    let style: UIFont.TextStyle
    let strong: Bool
    let quiet: Bool
    let cursor: Double?
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize

    init(runs: [InlineText.Run], style: UIFont.TextStyle, strong: Bool, quiet: Bool, cursor: Double?) {
        self.runs = runs
        self.style = style
        self.strong = strong
        self.quiet = quiet
        self.cursor = cursor
    }

    func makeUIView(context _: Context) -> RichTextView {
        RichTextView()
    }

    func updateUIView(_ view: RichTextView, context _: Context) {
        let words = RichInline.attributed(runs, look: look, style: style, strong: strong, quiet: quiet, cursor: cursor, traits: view.traitCollection)
        view.layout.look = look
        guard view.attributedText?.isEqual(to: words) != true else { return }
        view.attributedText = words
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: RichTextView, context _: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let fit = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: fit.height.rounded(.up))
    }
}
