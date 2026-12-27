import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// The editor's formatting bar, floating on glass over the keyboard as Slack's canvas has it: in rich text, the text style (Aa, a
/// small menu of Title, Heading, Subheading and Body, the current ticked), bold, italic, bullets, a checklist, a link and code, each
/// filled while the selection has it; in Markdown text the marks themselves (`#`, `**`, `-`, `[ ]`, a backtick, a link) and, last,
/// the keyboard put away. Each button is named with its state for VoiceOver. Its glyphs are symbols, the Aa and the marks among them,
/// and do not follow Dynamic Type, as no symbol does.
struct MarkdownBar: View {
    let editing: MarkdownEditing
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 0) {
            switch editing.mode {
            case .rich: rich
            case .text: marks
            }
        }
        .padding(.horizontal, Look.Space.xs + Look.Space.xs / 2)
        .frame(height: MarkdownBarMeasure.height)
        .glassEffect(.regular.tint(Color(look.surface)), in: .capsule)
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Formatting")
        .accessibilityIdentifier("knowledge-format-bar")
    }

    @ViewBuilder private var rich: some View {
        let state = editing.state
        Button { editing.stylesShown.toggle() } label: {
            BarCell(on: editing.stylesShown) { Text(MarkdownWords.styleGlyph).sailText(.panelTitle.weighted(.medium)) }
        }
        .buttonStyle(.plain)
        .tip(MarkdownWords.textStyle)
        .accessibilityLabel(MarkdownWords.textStyle)
        .accessibilityValue(state.style.map(MarkdownWords.style) ?? "")
        .accessibilityIdentifier("knowledge-bar-style")
        Spacer(minLength: 0)
        button(.bold, symbol: .bold, name: MarkdownWords.bold, on: state.bold, id: "bold")
        Spacer(minLength: 0)
        button(.italic, symbol: .italic, name: MarkdownWords.italic, on: state.italic, id: "italic")
        Spacer(minLength: 0)
        button(.bullets, symbol: .bullets, name: MarkdownWords.bullets, on: state.bullets, id: "bullets")
        Spacer(minLength: 0)
        button(.checklist, symbol: .checklist, name: MarkdownWords.checklist, on: state.checklist, id: "checklist")
        Spacer(minLength: 0)
        button(.link, symbol: .link, name: MarkdownWords.link, on: state.link, id: "link")
        Spacer(minLength: 0)
        button(.code, symbol: .code, name: MarkdownWords.code, on: state.code, id: "code")
    }

    @ViewBuilder private var marks: some View {
        mark(.heading, "#", name: MarkdownWords.headingMark, id: "heading")
        Spacer(minLength: 0)
        mark(.bold, "**", name: MarkdownWords.bold, id: "bold")
        Spacer(minLength: 0)
        mark(.bullets, "-", name: MarkdownWords.bullets, id: "bullets")
        Spacer(minLength: 0)
        mark(.checklist, "[ ]", name: MarkdownWords.checklist, id: "checklist")
        Spacer(minLength: 0)
        mark(.code, "`", name: MarkdownWords.code, id: "code")
        Spacer(minLength: 0)
        button(.link, symbol: .link, name: MarkdownWords.link, on: false, id: "link")
        Spacer(minLength: 0)
        button(.dismiss, symbol: .hideKeyboard, name: MarkdownWords.hideKeyboard, on: false, id: "dismiss")
    }

    private func button(_ act: MarkdownBarAct, symbol: BarSymbol, name: String, on: Bool, id: String) -> some View {
        Button { editing.perform(act) } label: { BarCell(on: on) { symbol.image } }
            .buttonStyle(.plain)
            .tip(name)
            .accessibilityLabel(name)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("knowledge-bar-" + id)
    }

    private func mark(_ act: MarkdownBarAct, _ glyph: String, name: String, id: String) -> some View {
        Button { editing.perform(act) } label: { BarCell(on: false) { Text(glyph).sailMono(.code.weighted(.semibold)) } }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityIdentifier("knowledge-bar-" + id)
    }
}

/// The bar with its text styles' menu over its Aa while that is open, as the editor's host shows it over the keyboard.
struct MarkdownBarStack: View {
    let editing: MarkdownEditing

    var body: some View {
        VStack(alignment: .leading, spacing: MarkdownBarMeasure.above) {
            Spacer(minLength: 0)
            if editing.stylesShown, editing.mode == .rich {
                EditorMenu(groups: [Self.styles(editing.state.style)]) { id in
                    guard let style = MarkdownStyle.allCases.first(where: { MarkdownWords.style($0) == id }) else { return }
                    editing.perform(.style(style))
                }
                .transition(.opacity)
                .accessibilityIdentifier("knowledge-style-menu")
            }
            MarkdownBar(editing: editing)
        }
    }

    static func styles(_ current: MarkdownStyle?) -> [EditorMenuRow] {
        MarkdownStyle.allCases.map { (style: MarkdownStyle) -> EditorMenuRow in
            EditorMenuRow(id: MarkdownWords.style(style), symbol: nil, title: MarkdownWords.style(style), ticked: current == style, style: style)
        }
    }

    /// How tall the stack stands: the bar, and the menu over it while it is open.
    static func height(_ editing: MarkdownEditing) -> Double {
        guard editing.stylesShown, editing.mode == .rich else { return MarkdownBarMeasure.height }
        return MarkdownBarMeasure.height + MarkdownBarMeasure.above + EditorMenuMeasure.height([styles(nil)])
    }
}

/// One of the bar's buttons: its glyph in a finger-sized circle, filled with the quiet well while what it toggles is on.
private struct BarCell<Glyph: View>: View {
    let on: Bool
    @ViewBuilder let glyph: () -> Glyph
    @Environment(\.look) private var look

    var body: some View {
        glyph()
            .foregroundStyle(Color(look.text))
            .frame(width: MarkdownBarMeasure.cell, height: MarkdownBarMeasure.cell)
            .background(on ? Color(look.fillWellStrong) : Color.clear, in: Circle())
            .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
            .contentShape(Rectangle())
    }
}

/// The bar's measures: as tall as a bar, its cells a control's size, 16 from the screen's sides and 8 over the keyboard.
enum MarkdownBarMeasure {
    static let height = Look.Size.bar + Look.Space.xs
    static let cell = Look.Size.controlRegular + Look.Space.xs
    static let side = Look.Space.l
    static let above = Look.Space.s
}

/// The editor's words.
enum MarkdownWords {
    static let textStyle = "Text style"
    static let styleGlyph = "Aa"
    static let bold = "Bold"
    static let italic = "Italic"
    static let bullets = "Bulleted list"
    static let checklist = "Checklist"
    static let link = "Link"
    static let code = "Code"
    static let headingMark = "Heading"
    static let hideKeyboard = "Hide keyboard"
    static let editing = "Editing"
    static let markdown = "Markdown"
    static let editAsMarkdown = "Edit as Markdown"
    static let editAsRich = "Edit as rich text"
    static let discard = "Discard changes"
    static let discardAsk = "Discard your changes?"
    static let discardNote = "The file stays as it was saved."
    static let linkTitle = "Link"
    static let linkPrompt = "Address"
    static let addLink = "Add link"
    static let saveLink = "Save link"
    static let removeLink = "Remove link"

    static func style(_ style: MarkdownStyle) -> String {
        switch style {
        case .title: "Title"
        case .heading: "Heading"
        case .subheading: "Subheading"
        case .body: "Body"
        }
    }
}
