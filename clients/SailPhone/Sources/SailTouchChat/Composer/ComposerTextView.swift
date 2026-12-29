import SailChat
import UIKit

/// The composer's text view: TextKit 1 with a layout manager of its own that draws the markers, bars and grounds, plain words in
/// and out (a paste is plain words, never rich text), Backspace at the start of a list item, a quote or a code block making it a
/// paragraph, and Return on a hardware keyboard sending where Shift or Option Return makes a new line.
@MainActor
final class ComposerTextView: UITextView {
    let layout = ComposerLayoutManager()
    /// What the empty last paragraph is: kept here, as no character holds it.
    var lastKind = ComposedText.Kind.paragraph {
        didSet { layout.lastKind = lastKind }
    }

    /// Called when Return (or Command Return) is pressed on a hardware keyboard.
    var onSend: (() -> Void)?
    /// Called when Backspace is pressed at the start of a paragraph that is not plain; true where it was taken.
    var onBackspaceAtStart: (() -> Bool)?
    /// Called when the width changes, which wraps the lines anew and so changes the height.
    var onWidth: ((Double) -> Void)?
    /// The field is owed the keyboard: it takes it now where it stands in a window, else as it is put in one, once. It stays owed
    /// where the field was refused the keys, and is asked again as it next comes to a window.
    var takesKeysOnceShown = false {
        didSet { takeOwedKeys() }
    }
    private var width = 0.0
    /// Its own undo, which what was written in one thread is never undone in another through: the edits the text view makes and the
    /// ones ``ComposerController`` makes are steps of this one.
    let history = UndoManager()

    override var undoManager: UndoManager? {
        history
    }

    init() {
        let storage = NSTextStorage()
        let container = NSTextContainer(size: .zero)
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        // The field measures its whole text, so no part of it is left to be laid out later.
        layout.allowsNonContiguousLayout = false
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        backgroundColor = .clear
        isScrollEnabled = false
                allowsEditingTextAttributes = false
        autocapitalizationType = .sentences
        smartQuotesType = .no
        smartDashesType = .no
        isAccessibilityElement = true
        accessibilityIdentifier = "composer-field"
        showsVerticalScrollIndicator = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        takeOwedKeys()
    }

    private func takeOwedKeys() {
        guard takesKeysOnceShown, window != nil else { return }
        if becomeFirstResponder() { takesKeysOnceShown = false }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != width {
            width = bounds.width
            onWidth?(width)
        }
    }

    /// The words as VoiceOver reads them: a reference its label and its kind, never its glyph's character.
    override var accessibilityValue: String? {
        get { textStorage.length == 0 ? super.accessibilityValue : ComposerEditing.spoken(textStorage) }
        set { super.accessibilityValue = newValue }
    }

    override func deleteBackward() {
        if selectedRange.length == 0, onBackspaceAtStart?() == true { return }
        super.deleteBackward()
    }

    /// A paste is the pasteboard's words as plain text.
    override func paste(_ sender: Any?) {
        guard let words = UIPasteboard.general.string else { return super.paste(sender) }
        insertText(words)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let press = presses.first(where: { $0.key?.keyCode == .keyboardReturnOrEnter }), let key = press.key, markedTextRange == nil else {
            return super.pressesBegan(presses, with: event)
        }
        if key.modifierFlags.contains(.shift) || key.modifierFlags.contains(.alternate) {
            insertText("\n")
        } else {
            onSend?()
        }
    }
}
