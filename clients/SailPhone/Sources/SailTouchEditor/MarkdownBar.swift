import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// The editor's formatting bar, floating on glass over the keyboard as Slack's canvas has it: in rich text, the text style (Aa, a
/// small menu of Title, Heading, Subheading and Body, the current ticked), bold, italic, bullets, a checklist, a link and code, each
/// filled while the selection has it; in Markdown text the marks themselves (`#`, `**`, `-`, `[ ]`, a backtick, a link) and, last,
/// the keyboard put away. Each button is named with its state for VoiceOver. It grows with Dynamic Type to the largest size before
/// the accessibility sizes (``MarkdownBarMeasure/largest``), so it never crowds the keyboard's row.
struct MarkdownBar: View {
    let editing: MarkdownEditing
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var height = MarkdownBarMeasure.height

    var body: some View {
        HStack(spacing: 0) {
            switch editing.mode {
            case .rich: rich
            case .text: marks
            }
        }
        .padding(.horizontal, Look.Space.xs + Look.Space.xs / 2)
        .frame(height: height)
        .glassEffect(.regular.tint(Color(look.surface)), in: .capsule)
        .overlay(Capsule().strokeBorder(Color(look.separator), lineWidth: Look.hairline))
        .sailDepth(.raised)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Formatting")
        .accessibilityIdentifier("markdown-format-bar")
    }

    @ViewBuilder private var rich: some View {
        let state = editing.state
        Button { editing.stylesShown.toggle() } label: {
            BarCell(on: editing.stylesShown) { Text(MarkdownWords.styleGlyph).sailText(.panelTitle.weighted(.medium)) }
        }
        .buttonStyle(.dim)
        .tip(MarkdownWords.textStyle)
        .accessibilityLabel(MarkdownWords.textStyle)
        .accessibilityValue(state.style.map(MarkdownWords.style) ?? "")
        .accessibilityIdentifier("markdown-bar-style")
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
            .buttonStyle(.dim)
            .tip(name)
            .accessibilityLabel(name)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("markdown-bar-" + id)
    }

    private func mark(_ act: MarkdownBarAct, _ glyph: String, name: String, id: String) -> some View {
        Button { editing.perform(act) } label: { BarCell(on: false) { Text(glyph).sailMono(.code.weighted(.semibold)) } }
            .buttonStyle(.dim)
            .tip(name)
            .accessibilityLabel(name)
            .accessibilityIdentifier("markdown-bar-" + id)
    }
}

/// The bar with its text styles' menu over its Aa while that is open, as the editor's host shows it over the keyboard.
struct MarkdownBarStack: View {
    let editing: MarkdownEditing

    var body: some View {
        VStack(alignment: .leading, spacing: MarkdownBarMeasure.above) {
            Spacer(minLength: 0)
            Passing(editing.stylesShown && editing.mode == .rich, by: .menu, from: .bottomLeading, gone: { editing.stylesStanding = false }) {
                EditorMenu(groups: [Self.styles(editing.state.style)]) { id in
                    guard let style = MarkdownStyle.allCases.first(where: { MarkdownWords.style($0) == id }) else { return }
                    editing.perform(.style(style))
                }
                .onAppear { editing.stylesStanding = true }
                .accessibilityAction(.escape) { editing.stylesShown = false }
                .accessibilityIdentifier("markdown-style-menu")
            }
            MarkdownBar(editing: editing)
                .dynamicTypeSize(...MarkdownBarMeasure.largest)
        }
    }

    static func styles(_ current: MarkdownStyle?) -> [EditorMenuRow] {
        MarkdownStyle.allCases.map { (style: MarkdownStyle) -> EditorMenuRow in
            EditorMenuRow(id: MarkdownWords.style(style), symbol: nil, title: MarkdownWords.style(style), ticked: current == style, style: style)
        }
    }

    /// How tall the stack stands at the type size of `traits`: the bar, and the menu over it while it is open and until it has
    /// faded out, so its way out is not cut off by the room going first.
    @MainActor
    static func height(_ editing: MarkdownEditing, traits: UITraitCollection) -> Double {
        let bar = MarkdownBarMeasure.scaled(MarkdownBarMeasure.height, traits: traits)
        guard editing.stylesStanding || (editing.stylesShown && editing.mode == .rich) else { return bar }
        return bar + MarkdownBarMeasure.above + EditorMenuMeasure.height([styles(nil)], traits: traits)
    }
}

/// One of the bar's buttons: its glyph in a finger-sized circle, filled with the quiet well while what it toggles is on.
private struct BarCell<Glyph: View>: View {
    let on: Bool
    @ViewBuilder let glyph: () -> Glyph
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var cell = MarkdownBarMeasure.cell

    var body: some View {
        glyph()
            .foregroundStyle(Color(look.text))
            .frame(width: cell, height: cell)
            .background(on ? Color(look.fillWellStrong) : Color.clear, in: Circle())
            .touchTarget()
    }
}

/// The bar's measures: as tall as a bar, its cells a control's size, 16 from the screen's sides and 8 over the keyboard.
enum MarkdownBarMeasure {
    static let height = Look.Size.bar + Look.Space.xs
    static let cell = Look.Size.controlRegular + Look.Space.xs
    static let side = Look.Space.l
    static let above = Look.Space.s
    /// The largest type size the bar grows to.
    static let largest = DynamicTypeSize.xxxLarge

    /// `value` grown as the bar grows at the type size of `traits`.
    @MainActor
    static func scaled(_ value: Double, traits: UITraitCollection) -> Double {
        let capped = traits.preferredContentSizeCategory > .extraExtraExtraLarge ? UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge) : traits
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: value, compatibleWith: capped)
    }
}

/// The editor's words.
public enum MarkdownWords {
    public static let textStyle = "Text style"
    public static let styleGlyph = "Aa"
    public static let bold = "Bold"
    public static let italic = "Italic"
    public static let bullets = "Bulleted list"
    public static let checklist = "Checklist"
    public static let link = "Link"
    public static let code = "Code"
    public static let headingMark = "Heading"
    public static let hideKeyboard = "Hide keyboard"
    public static let markdown = "Markdown"
    public static let editAsMarkdown = "Edit as Markdown"
    public static let editAsRich = "Edit as rich text"
    public static let discard = "Discard changes"
    public static let discardAsk = "Discard your changes?"
    public static let linkTitle = "Link"
    public static let linkPrompt = "Address"
    public static let addLink = "Add link"
    public static let saveLink = "Save link"
    public static let removeLink = "Remove link"
    public static let done = "Done"
    public static let saving = "Saving"
    public static let referenceNote = "Edit as Markdown to change"
    public static let tick = "Tick"
    public static let untick = "Untick"

    public static func style(_ style: MarkdownStyle) -> String {
        switch style {
        case .title: "Title"
        case .heading: "Heading"
        case .subheading: "Subheading"
        case .body: "Body"
        }
    }
}
