import SailAPI
import SailLook
import SwiftUI

extension Kit {
    /// The text field with many lines (DESIGN-SYSTEM.md section 5, TextField): the same label, box, edges and helper or error line,
    /// its box as tall as what it holds, from ``FormMeasure/areaLines``' least lines to its most, where it scrolls. Return breaks the
    /// line. `code`: what is typed is set in the mono `code` face (Markdown, a prompt, a command). `fills`: its box takes the height
    /// its page has left over where that is more than its lines need (a form whose text is the main thing, on a page that
    /// ``FormPage`` fills), and its text scrolls inside it. Drawn offscreen, where no AppKit text view stands, its words are drawn still.
    public struct TextArea: View {
        let label: String?
        @Binding var text: String
        let placeholder: String
        let helper: String?
        let error: FieldProblem?
        let code: Bool
        let fills: Bool
        let id: String?
        @FocusState private var focused: Bool
        @State private var hovering = false
        @Environment(\.look) private var look
        @Environment(\.isEnabled) private var enabled
        @Environment(\.kitShows) private var shows
        @Environment(\.mono) private var mono
        @Environment(\.drawsOffscreen) private var offscreen

        public init(
            _ label: String? = nil, text: Binding<String>, placeholder: String = "", helper: String? = nil, error: FieldProblem? = nil, code: Bool = false,
            fills: Bool = false, id: String? = nil
        ) {
            self.label = label
            _text = text
            self.placeholder = placeholder
            self.helper = helper
            self.error = error
            self.code = code
            self.fills = fills
            self.id = id
        }

        private var font: Font {
            code ? mono.code : .interface(FieldSize.regular.text)
        }

        private var lines: ClosedRange<Int> {
            FormMeasure.areaLines.least ... FormMeasure.areaLines.most
        }

        public var body: some View {
            Kit.FormField(label, helper: helper, error: error) {
                Kit.FieldStill(text: Self.measured(text), placeholder: placeholder, font: font, lines: lines)
                    .opacity((offscreen && !fills) || text.isEmpty ? 1 : 0)
                    .accessibilityHidden(true)
                    .frame(maxHeight: fills ? .infinity : nil, alignment: .topLeading)
                    .overlay(alignment: .topLeading) { if offscreen, fills, !text.isEmpty { still } }
                    .overlay { if !offscreen { editor } }
                    .fieldBox(.regular, FieldState(enabled: enabled, hovered: hovering || shows.hovered, editing: focused || shows.focused, failed: error != nil), grows: true)
                    .onHover { hovering = $0 }
            }
        }

        /// A box that fills, drawn offscreen: its words as far down as the box reaches, as the text view shows them, not only the
        /// lines that measure it.
        private var still: some View {
            Kit.FieldStill(text: text, placeholder: placeholder, font: font, lines: lines.lowerBound ... .max).frame(maxHeight: .infinity, alignment: .topLeading)
        }

        /// The text view over the words that measure it, its own side padding taken off so its words start where a field's do.
        private var editor: some View {
            TextEditor(text: $text)
                .font(font)
                .foregroundStyle(Color(look.text))
                .tint(Color(look.text))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.automatic)
                .padding(.horizontal, -FormMeasure.editorSides)
                .focused($focused)
                .accessibilityLabel(label ?? placeholder)
                .accessibilityHint(hint)
                .accessibilityIdentifier(id ?? "")
        }

        /// What VoiceOver says of the text view after its name: what is wrong, the sentence then what to do, else its helper.
        private var hint: String {
            error?.lines.joined(separator: " ") ?? helper ?? ""
        }

        /// What measures the box for `text`: a line that ends in a line break counts the empty line after it, as the text view shows it.
        static func measured(_ text: String) -> String {
            text.hasSuffix("\n") ? text + " " : text
        }
    }
}
