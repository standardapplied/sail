import SailDesign
import SailTouchLook
import SwiftUI
import UIKit

/// The editor of a knowledge file that is not Markdown (a table, JSON, YAML, TOML, plain text): UIKit's text view holding the file's own
/// words in the code face, with nothing of Markdown's (no paint, no list carried on by Return, no shorthand turned into marks, which would
/// rewrite a YAML list or a CSV line as it is typed) and nothing of the system's that changes words unasked: smart quotes, dashes and
/// insert-delete, autocorrection, spell check and capitals all off. It keeps the words as given, a CRLF or a final line break included;
/// a change is told (`touched`), never compared, and the words are read at a save.
@MainActor
public final class PlainTextEditing: NSObject, UITextViewDelegate {
    public let view = UITextView()
    /// The person typed something.
    public var touched: () -> Void = {}

    override public init() {
        super.init()
        view.delegate = self
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.autocapitalizationType = .none
        view.dataDetectorTypes = []
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.accessibilityIdentifier = "knowledge-editor"
    }

    /// The words as they stand.
    public var text: String {
        view.text ?? ""
    }

    /// Opens `words` in the code face at the person's type size and the look's ink, at their top.
    public func open(_ words: String, look: Look, traits: UITraitCollection) {
        dress(look: look, traits: traits)
        view.text = words
        view.selectedRange = NSRange(location: 0, length: 0)
        view.setContentOffset(.zero, animated: false)
    }

    /// The code face at the person's type size and the look's ink, the words untouched.
    public func dress(look: Look, traits: UITraitCollection) {
        view.font = TouchFont.ui(TouchFont.mono(.code, size: TouchScale.scaled(TextStyle<TextFace.Mono>.code.size, traits: traits)))
        view.textColor = UIColor(look.text)
        view.tintColor = UIColor(look.text)
    }

    public func textViewDidChange(_: UITextView) {
        touched()
    }
}

/// The plain editor's text view in a SwiftUI page, inset as the page's words are.
public struct PlainEditorView: UIViewRepresentable {
    let editing: PlainTextEditing

    public init(editing: PlainTextEditing) {
        self.editing = editing
    }

    public func makeUIView(context _: Context) -> UITextView {
        editing.view.textContainerInset = UIEdgeInsets(top: Look.Space.s, left: Look.Space.l, bottom: Look.Space.xxl, right: Look.Space.l)
        return editing.view
    }

    public func updateUIView(_: UITextView, context _: Context) {}
}
