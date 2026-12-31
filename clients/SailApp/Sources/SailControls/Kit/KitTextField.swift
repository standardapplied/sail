import AppKit
import SailAPI
import SailLook
import SwiftUI

extension Kit {
    /// The one text field (DESIGN-SYSTEM.md section 5, TextField): a label above (`small` 500 `ink-2`, 6 over the box), the box, and
    /// a helper line under it, or in its place what is wrong with it (``FieldProblem``, as ``FormField`` draws it). The box (``FieldBox``) takes the edge of each state; an optional leading icon 14 in `ink-3` at the inset, and a
    /// trailing clear while it holds the keys and text. Disabled dims the box alone; read-only shows the value on the well. Drawn
    /// offscreen, where no AppKit field stands, its words are drawn still (``FieldStill``). `code`:
    /// what is typed is set in the mono `code` face (a code pasted from a page), its placeholder still in the interface's, drawn under
    /// the empty field, as a field's own prompt takes the field's face; and nothing the system offers to change in typed words touches
    /// it (``CodeEditing``). `takesKeys`: it holds the keys as it appears, and again as it comes back on, a form's first field.
    public struct TextField: View {
        let label: String?
        @Binding var text: String
        let placeholder: String
        let helper: String?
        let error: FieldProblem?
        let size: FieldSize
        let icon: KitIcon?
        let secure: Bool
        let readOnly: Bool
        let code: Bool
        let takesKeys: Bool
        let id: String?
        @FocusState private var focused: Bool
        @State private var hovering = false
        @Environment(\.look) private var look
        @Environment(\.isEnabled) private var enabled
        @Environment(\.kitShows) private var shows
        @Environment(\.mono) private var mono
        @Environment(\.drawsOffscreen) private var offscreen

        public init(
            _ label: String? = nil, text: Binding<String>, placeholder: String = "", helper: String? = nil, error: FieldProblem? = nil,
            size: FieldSize = .regular, icon: KitIcon? = nil, secure: Bool = false, readOnly: Bool = false, code: Bool = false, takesKeys: Bool = false,
            id: String? = nil
        ) {
            self.label = label
            _text = text
            self.placeholder = placeholder
            self.helper = helper
            self.error = error
            self.size = size
            self.icon = icon
            self.secure = secure
            self.readOnly = readOnly
            self.code = code
            self.takesKeys = takesKeys
            self.id = id
        }

        public var body: some View {
            Kit.FormField(label, helper: helper, error: error) {
                HStack(spacing: FieldSize.gap) {
                    if let icon { Kit.Icon(icon, side: FieldSize.mark).foregroundStyle(Color(look.textTertiary)) }
                    entry
                    if focused, !text.isEmpty, !readOnly {
                        SwiftUI.Button { text = "" } label: { Kit.Icon(.symbol(.close), side: FieldSize.mark) }
                            .buttonStyle(PressStyle())
                            .foregroundStyle(Color(look.textTertiary))
                            .accessibilityLabel(KitWords.clear)
                    }
                }
                .fieldBox(size, FieldState(enabled: enabled, hovered: hovering || shows.hovered, editing: focused || shows.focused, failed: error != nil, readOnly: readOnly))
                .onHover { hovering = $0 }
            }
        }

        /// What VoiceOver says of the field after its name: what is wrong, the sentence then what to do, else its helper.
        private var hint: String {
            error?.lines.joined(separator: " ") ?? helper ?? ""
        }

        @ViewBuilder private var entry: some View {
            if offscreen {
                Kit.FieldStill(text: secure ? String(repeating: "•", count: text.count) : text, placeholder: placeholder, font: code ? mono.code : .interface(size.text))
            } else {
                Group {
                    if secure {
                        SecureField(placeholder, text: $text, prompt: prompt)
                    } else if code {
                        SwiftUI.TextField("", text: $text)
                            .autocorrectionDisabled()
                            .background(alignment: .leading) {
                                if text.isEmpty { prompt.lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
                            }
                            .background(CodeEditing(editing: focused))
                    } else {
                        SwiftUI.TextField(placeholder, text: $text, prompt: prompt)
                    }
                }
                .textFieldStyle(.plain)
                .font(code ? mono.code : .interface(size.text))
                .foregroundStyle(Color(look.text))
                .tint(Color(look.text))
                .disabled(readOnly)
                .focused($focused)
                .task { if takesKeys { focused = true } }
                .onChange(of: enabled) { _, on in if on, takesKeys { focused = true } }
                .accessibilityLabel(label ?? placeholder)
                .accessibilityHint(hint)
                .accessibilityIdentifier(id ?? "")
            }
        }

        private var prompt: Text {
            Text(placeholder).font(.interface(size.text)).foregroundStyle(Color(look.textTertiary))
        }
    }
}

extension View {
    /// The field's box round this content (DESIGN-SYSTEM.md section 5, TextField): `size`'s height and inset, the field's ground
    /// at a control's corner, the edge `state` gives and the soft halo outside it while it holds the keys; dimmed while off.
    /// `grows`: it holds lines of text, and is as tall as they are with a one-line field's room over and under them, never
    /// shorter than `size`.
    func fieldBox(_ size: FieldSize, _ state: FieldState, grows: Bool = false) -> some View {
        modifier(FieldBox(size: size, state: state, grows: grows))
    }
}

private struct FieldBox: ViewModifier {
    let size: FieldSize
    let state: FieldState
    let grows: Bool
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        let paint = FieldPaint(size, state, look: look), box = RoundedRectangle(cornerRadius: Look.Corner.control)
        content
            .padding(.horizontal, size.inset)
            .padding(.vertical, grows ? FormMeasure.areaInset(size) : 0)
            .frame(minHeight: size.height, maxHeight: grows ? nil : size.height)
            .background(box.fill(Color(paint.fill)))
            .overlay(box.strokeBorder(paint.edge.map { Color($0) } ?? .clear, lineWidth: Look.hairline))
            .overlay {
                if let halo = paint.halo {
                    RoundedRectangle(cornerRadius: Look.Corner.control + FieldPaint.haloWidth)
                        .strokeBorder(Color(halo), lineWidth: FieldPaint.haloWidth)
                        .padding(-FieldPaint.haloWidth)
                        .allowsHitTesting(false)
                }
            }
            .opacity(paint.boxOpacity)
    }
}

extension Kit {
    /// A name typed over where it stands (DESIGN-SYSTEM.md section 6, ListRow, Renaming): the row's 20 pt field on the field's
    /// ground with the focus edge, the name's own style, its text all chosen as it takes the keys. Return keeps what is typed, as a
    /// click away does; Escape reverts. It ends once.
    public struct RenameField: View {
        let end: (String?) -> Void
        @State private var text: String
        @State private var ended = false
        @FocusState private var focused: Bool
        @Environment(\.look) private var look

        public init(_ name: String, end: @escaping (String?) -> Void) {
            self.end = end
            _text = State(initialValue: name)
        }

        public var body: some View {
            SwiftUI.TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.interface(.label))
                .foregroundStyle(Color(look.text))
                .tint(Color(look.text))
                .fieldBox(.row, FieldState(editing: true))
                .focused($focused)
                .task { focused = true }
                .onSubmit { finish(text) }
                .onExitCommand { finish(nil) }
                .onChange(of: focused) { _, holds in
                    if !holds { finish(text) }
                }
        }

        private func finish(_ typed: String?) {
            guard !ended else { return }
            ended = true
            end(typed)
        }
    }

    /// The band's search line (DESIGN-SYSTEM.md section 5, SearchField): 28 tall, up to 480 wide, on the hover fill with no edge and
    /// the chosen fill under the pointer; a lens, the place it searches as its placeholder and the ⌘K keycap at its end. Pressed, it
    /// tells `open`, which makes it the jump field.
    public struct SearchField: View {
        let placeholder: String
        let key: String
        let open: () -> Void
        @State private var hovering = false
        @Environment(\.look) private var look
        @Environment(\.mono) private var mono
        @Environment(\.isFocused) private var focused
        @Environment(\.kitShows) private var shows

        public init(_ placeholder: String, key: String = KitWords.searchKey, open: @escaping () -> Void) {
            self.placeholder = placeholder
            self.key = key
            self.open = open
        }

        public var body: some View {
            SwiftUI.Button(action: open) {
                HStack(spacing: FieldSize.gap) {
                    Kit.Icon(.symbol(.lens), side: FieldSize.mark)
                    Text(placeholder).font(.interface(.label)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Kit.Keycap(key)
                }
                .foregroundStyle(Color(look.textTertiary))
                .padding(.leading, FieldSize.small.inset)
                .padding(.trailing, Look.Space.xs)
                .frame(maxWidth: Look.readableWidth, minHeight: FieldSize.small.height, maxHeight: FieldSize.small.height)
                .background(RoundedRectangle(cornerRadius: Look.Corner.control).fill(Color(hovering || shows.hovered ? look.fillChosen : look.fillHover)))
                .animation(KitMotion.leaving(hovering), value: hovering)
                .contentShape(RoundedRectangle(cornerRadius: Look.Corner.control))
            }
            .buttonStyle(.plain)
            .focusRing(focused, radius: Look.Corner.control)
            .onHover { hovering = $0 }
            .accessibilityLabel(placeholder)
        }
    }

    /// A key shown alone: `key` in mono `ink-3` on `well-2`, in a mark's corner.
    public struct Keycap: View {
        let key: String
        @Environment(\.look) private var look
        @Environment(\.mono) private var mono

        public init(_ key: String) {
            self.key = key
        }

        public var body: some View {
            Text(key)
                .font(mono.key)
                .foregroundStyle(Color(look.textTertiary))
                .padding(.horizontal, KeycapSize.side)
                .padding(.vertical, KeycapSize.over)
                .background(RoundedRectangle(cornerRadius: Look.Corner.mark).fill(Color(look.fillWellStrong)))
        }
    }
}

/// The few words the kit says itself.
public enum KitWords {
    public static let clear = "Clear", searchKey = "⌘K", more = "More", close = "Close", filter = "Filter", dismiss = "Dismiss"
    public static let copy = "Copy", copied = "Copied"
}

/// What the window's field editor does to words typed in it on its own: correct their spelling, check it as they are typed, replace
/// text, turn quotes and dashes typographic, offer completions, and find dates, addresses and links in them.
package struct FieldEditorFlags: Equatable {
    package var correctsSpelling: Bool
    package var checksSpelling: Bool
    package var replacesText: Bool
    package var substitutesQuotes: Bool
    package var substitutesDashes: Bool
    package var completes: Bool
    package var detectsData: Bool
    package var detectsLinks: Bool

    /// None of it: a code is typed or pasted as it is, character for character.
    package static let none = FieldEditorFlags(
        correctsSpelling: false, checksSpelling: false, replacesText: false, substitutesQuotes: false, substitutesDashes: false, completes: false,
        detectsData: false, detectsLinks: false
    )

    package init(
        correctsSpelling: Bool, checksSpelling: Bool, replacesText: Bool, substitutesQuotes: Bool, substitutesDashes: Bool, completes: Bool, detectsData: Bool,
        detectsLinks: Bool
    ) {
        self.correctsSpelling = correctsSpelling
        self.checksSpelling = checksSpelling
        self.replacesText = replacesText
        self.substitutesQuotes = substitutesQuotes
        self.substitutesDashes = substitutesDashes
        self.completes = completes
        self.detectsData = detectsData
        self.detectsLinks = detectsLinks
    }

    /// What `editor` does now.
    @MainActor
    package init(of editor: NSTextView) {
        self.init(
            correctsSpelling: editor.isAutomaticSpellingCorrectionEnabled, checksSpelling: editor.isContinuousSpellCheckingEnabled,
            replacesText: editor.isAutomaticTextReplacementEnabled, substitutesQuotes: editor.isAutomaticQuoteSubstitutionEnabled,
            substitutesDashes: editor.isAutomaticDashSubstitutionEnabled, completes: editor.isAutomaticTextCompletionEnabled,
            detectsData: editor.isAutomaticDataDetectionEnabled, detectsLinks: editor.isAutomaticLinkDetectionEnabled
        )
    }

    /// `editor` set to do what these say; what it did before.
    @MainActor
    @discardableResult
    package func apply(to editor: NSTextView) -> FieldEditorFlags {
        let before = FieldEditorFlags(of: editor)
        editor.isAutomaticSpellingCorrectionEnabled = correctsSpelling
        editor.isContinuousSpellCheckingEnabled = checksSpelling
        editor.isAutomaticTextReplacementEnabled = replacesText
        editor.isAutomaticQuoteSubstitutionEnabled = substitutesQuotes
        editor.isAutomaticDashSubstitutionEnabled = substitutesDashes
        editor.isAutomaticTextCompletionEnabled = completes
        editor.isAutomaticDataDetectionEnabled = detectsData
        editor.isAutomaticLinkDetectionEnabled = detectsLinks
        return before
    }
}

/// While a code field holds the keys, the window's field editor, which every field of the window shares, does nothing to what is typed
/// (``FieldEditorFlags/none``); as the field lets the keys go, the editor does again what it did before, so no other field changes.
struct CodeEditing: NSViewRepresentable {
    let editing: Bool

    func makeNSView(context _: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        let hardening = context.coordinator, editing = editing
        Task { @MainActor [weak view] in hardening.editing(editing, in: view?.window) }
    }

    func makeCoordinator() -> Hardening {
        Hardening()
    }

    static func dismantleNSView(_: NSView, coordinator: Hardening) {
        coordinator.editing(false, in: nil)
    }

    /// The field editor hardened, and what it did before.
    @MainActor
    final class Hardening {
        private(set) var held: (editor: NSTextView, before: FieldEditorFlags)?

        func editing(_ editing: Bool, in window: NSWindow?) {
            if editing, held == nil, let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
                held = (editor, FieldEditorFlags.none.apply(to: editor))
            } else if !editing, let held {
                held.before.apply(to: held.editor)
                self.held = nil
            }
        }
    }
}
