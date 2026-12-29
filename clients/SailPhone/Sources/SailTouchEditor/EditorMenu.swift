import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI
import UIKit

/// One row of an editor's small menu: its glyph (none for a text style's row), its words, ticked where it is the one in force, and in
/// the danger ink where it destroys.
public struct EditorMenuRow: Identifiable, Equatable {
    public let id: String
    public let symbol: Symbol?
    public let title: String
    var ticked = false
    var destroys = false
    /// A text style's row, its words drawn in that style.
    var style: MarkdownStyle?

    public init(id: String, symbol: Symbol?, title: String, ticked: Bool = false, destroys: Bool = false) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.ticked = ticked
        self.destroys = destroys
    }

    init(id: String, symbol: Symbol?, title: String, ticked: Bool = false, style: MarkdownStyle?) {
        self.init(id: id, symbol: symbol, title: title, ticked: ticked)
        self.style = style
    }
}

/// An editor's small menu, as drawn: a raised glass card of rows a finger tall, groups apart by space alone, the row in force ticked.
/// The editor's More menu (under the bar's More) and its text styles (over the formatting bar's Aa).
public struct EditorMenu: View {
    let groups: [[EditorMenuRow]]
    let pick: (String) -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var rowHeight = EditorMenuMeasure.row

    public init(groups: [[EditorMenuRow]], pick: @escaping (String) -> Void) {
        self.groups = groups
        self.pick = pick
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EditorMenuMeasure.apart) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, rows in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in line(row) }
                }
            }
        }
        .padding(.vertical, EditorMenuMeasure.inset)
        .frame(width: EditorMenuMeasure.width)
        .glassEffect(.regular.tint(Color(look.surface)), in: RoundedRectangle(cornerRadius: EditorMenuMeasure.corner, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    /// A row's words: in the body's style, or a text style's row in its own, as the editor draws it.
    @ViewBuilder private func words(_ row: EditorMenuRow) -> some View {
        switch row.style {
        case .title?: Text(row.title).sailTitle(.pageTitle)
        case .heading?: Text(row.title).sailText(.panelTitle)
        case .subheading?: Text(row.title).sailText(.body.weighted(.semibold))
        case .body?, nil: Text(row.title).sailText(.body)
        }
    }

    private func line(_ row: EditorMenuRow) -> some View {
        let ink = row.destroys ? Color(look.error) : Color(look.text)
        let tall = rowHeight
        return Button { pick(row.id) } label: {
            HStack(spacing: Look.Space.m) {
                if let symbol = row.symbol {
                    Image(systemName: symbol.rawValue).sailSymbol(.xl).foregroundStyle(ink).frame(width: Look.Size.touchGlyphBox)
                }
                words(row).foregroundStyle(ink).lineLimit(1)
                Spacer(minLength: 0)
                if row.ticked {
                    Image(systemName: Symbol.check.rawValue).sailSymbol(.m, weight: .semibold).foregroundStyle(Color(look.text))
                }
            }
            .padding(.horizontal, Look.Space.l)
            .frame(height: tall)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row)
        .tip(row.title)
        .accessibilityAddTraits(row.ticked ? .isSelected : [])
        .accessibilityIdentifier("editor-menu-" + row.id)
    }
}

public extension View {
    /// The editor's More over this page, under the bar's trailing end while `shown`: it comes and goes as a menu does
    /// (``TouchPassage/menu``, from its top trailing corner, nearest the bar's More), and a tap anywhere else on the page puts it
    /// away. `identifier` names the menu to a test.
    func editorMenu(shown: Binding<Bool>, identifier: String, groups: [[EditorMenuRow]], pick: @escaping (String) -> Void) -> some View {
        overlay(alignment: .topTrailing) {
            ZStack(alignment: .topTrailing) {
                if shown.wrappedValue {
                    Color.clear.contentShape(Rectangle()).onTapGesture { shown.wrappedValue = false }.accessibilityHidden(true)
                }
                Passing(shown.wrappedValue, by: .menu, from: .topTrailing) {
                    EditorMenu(groups: groups, pick: pick)
                        .padding(.trailing, Look.Space.l)
                        .padding(.top, Look.Space.xs)
                        .accessibilityAction(.escape) { shown.wrappedValue = false }
                        .accessibilityIdentifier(identifier)
                }
            }
        }
    }
}


/// The small menu's measures: the drawing's card, 232 wide with rows 46 tall, a card's corner.
enum EditorMenuMeasure {
    static let width = 232.0
    static let row = Look.Size.bar + Look.Space.xs / 2
    static let inset = Look.Space.xs + Look.Space.xs / 2
    static let apart = Look.Space.s
    static let corner = Look.Corner.touchCard - Look.Space.xs

    /// How tall a menu of `groups` stands at the type size of `traits`.
    @MainActor
    static func height(_ groups: [[EditorMenuRow]], traits: UITraitCollection) -> Double {
        let rows = groups.reduce(0) { $0 + $1.count }
        let tall = UIFontMetrics(forTextStyle: .body).scaledValue(for: row, compatibleWith: traits)
        return Double(rows) * tall + inset * 2 + apart * Double(max(0, groups.count - 1))
    }
}
