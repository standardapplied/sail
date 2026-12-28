import SailDesign
import SailTouchLook
import SwiftUI
import UIKit

/// When a backspace lets a filter's chip go, apart from the field: a fresh press on a field already empty. A press that empties the
/// words, and the presses that follow it closer than ``repeatWindow`` (a held backspace's repeats, each one keeping the window open),
/// never do, so holding backspace over the last words leaves the chip; letting go and pressing again takes it. Typing over a selection
/// (select all, paste over) is no backspace and never takes it.
struct SearchBackspace {
    /// Longer than a held key's repeat (the keyboard repeats about every tenth of a second) and shorter than a deliberate second press.
    static let repeatWindow = 0.5
    /// When a backspace last left the field empty, or found it empty.
    private var emptiedAt: Date?

    /// A backspace pressed at `now` on a field holding `words`: whether it lets the chip go.
    mutating func press(words: String, now: Date) -> Bool {
        guard words.isEmpty else { return false }
        defer { emptiedAt = now }
        guard let emptiedAt else { return true }
        return now.timeIntervalSince(emptiedAt) >= Self.repeatWindow
    }

    /// The field's own delete done at `now`, leaving `words`.
    mutating func deleted(leaving words: String, now: Date) {
        emptiedAt = words.isEmpty ? now : nil
    }
}

/// The Search tab's text field: UIKit's, so a backspace on an empty field can be heard (the software keyboard tells a SwiftUI field
/// nothing of one), which lets a filter's chip go (``SearchBackspace``) and says so to VoiceOver. Everything else is a plain field's.
@MainActor
final class SearchTextField: UITextField {
    /// A backspace on the empty field that lets the chip go; nil while there is no chip.
    var onEmptyBackspace: (() -> Void)?
    /// The clock a backspace's repeat is told by; a test's own.
    var now: () -> Date = { Date() }
    private var backspace = SearchBackspace()

    override func deleteBackward() {
        if backspace.press(words: text ?? "", now: now()), let onEmptyBackspace {
            onEmptyBackspace()
            UIAccessibility.post(notification: .announcement, argument: SearchWords.filterRemoved)
        }
        super.deleteBackward()
        backspace.deleted(leaving: text ?? "", now: now())
    }
}

/// The foot field's words: ``SearchTextField`` in SwiftUI, its words, its focus and Return bound to the page's; the placeholder its
/// own, in the quiet ink, centred while it rests; the body's face at the type size the page is set in; autocorrection off and the
/// search key. To VoiceOver, the placeholder is its label, the words its value, and a read in flight its hint.
struct SearchWordsField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let centred: Bool
    let reading: Bool
    let look: Look
    let submit: () -> Void
    /// A backspace on the empty field: the chip let go; nil while there is none.
    let emptyBackspace: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> SearchTextField {
        let field = SearchTextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.edited(_:)), for: .editingChanged)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.returnKeyType = .search
        field.clearButtonMode = .never
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.accessibilityIdentifier = "search-field"
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: SearchTextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(context.environment.dynamicTypeSize))
        let font = TouchWords(.body, size: TouchScale.scaled(TextStyle<TextFace.Sans>.body.size, traits: traits)).ui()
        if field.font != font { field.font = font }
        field.textColor = UIColor(Color(look.text))
        field.tintColor = UIColor(Color(look.text))
        field.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: UIColor(Color(look.textTertiary)), .font: font])
        field.textAlignment = centred ? .center : .natural
        field.onEmptyBackspace = emptyBackspace
        field.accessibilityLabel = placeholder
        field.accessibilityHint = reading ? SearchWords.searching : nil
        if focused, !field.isFirstResponder {
            Task { @MainActor in field.becomeFirstResponder() }
        } else if !focused, field.isFirstResponder {
            field.resignFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView field: SearchTextField, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? field.intrinsicContentSize.width, height: field.intrinsicContentSize.height)
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SearchWordsField

        init(_ parent: SearchWordsField) {
            self.parent = parent
        }

        @objc func edited(_ field: UITextField) {
            let words = field.text ?? ""
            if parent.text != words { parent.text = words }
        }

        func textFieldDidBeginEditing(_: UITextField) {
            if !parent.focused { parent.focused = true }
        }

        func textFieldDidEndEditing(_: UITextField) {
            if parent.focused { parent.focused = false }
        }

        func textFieldShouldReturn(_: UITextField) -> Bool {
            parent.submit()
            parent.focused = false
            return false
        }
    }
}
