import SailLook
import SwiftUI

/// A menu open on screen: its keys and highlight (``MenuKeys``), what to do with a choice, and the submenu open from it.
@MainActor @Observable
package final class MenuState {
    var keys: MenuKeys
    /// The row whose submenu shows.
    package var opened: String?
    /// Told of what the pointer or the keys did.
    var effect: (MenuKeys.Effect) -> Void = { _ in }
    /// Told the pointer came to rest on a row.
    var rested: (MenuChoice) -> Void = { _ in }

    package init(_ items: [MenuItem], byKeys: Bool) {
        keys = MenuKeys(items, byKeys: byKeys)
    }

    func press(_ key: MenuKeys.Key) {
        effect(keys.press(key, at: CACurrentMediaTime()))
    }

    package func point(at id: String?) {
        keys.point(at: id)
    }

    func rest(on choice: MenuChoice) {
        keys.point(at: choice.id)
        rested(choice)
    }

    func choose(_ choice: MenuChoice) {
        keys.point(at: choice.id)
        guard choice.enabled else { return }
        effect(choice.submenu == nil ? .choose(choice) : .openSubmenu(choice))
    }
}

/// A menu's rows inside its box's 4 pt padding, which the box (``Popover``) keeps (DESIGN-SYSTEM.md section 5, Menu): rows 28 with their text 14 from the box's edge (38 after
/// the icon column, present on every row where any has an icon), the shortcut in `key` `ink-3` at the end, the value in force's 12
/// check in `ink`, a submenu's 10 chevron in `ink-3`; heads 24 in `small` 500 `ink-3` at the text column; separators a 1 px `line`
/// with 4 over and under; one highlight on the `selected` fill at a control's corner, shared by the pointer and the keys; a row
/// that is off dimmed, its reason its tooltip; a destructive row in the danger. Past ten rows it scrolls, under a filter field.
package struct MenuBox: View {
    let state: MenuState
    let head: AnyView?

    package init(state: MenuState, head: AnyView? = nil) {
        self.state = state
        self.head = head
    }

    @Environment(\.look) private var look
    @Environment(\.mono) private var mono

    package var body: some View {
        let items = state.keys.items, icons = items.contains { $0.choice?.icon != nil }
        VStack(alignment: .leading, spacing: 0) {
            if let head {
                head
                separator
            }
            if state.keys.filters {
                filter(icons: icons)
                separator
            }
            if items.compactMap(\.choice).count > MenuMeasure.mostRows {
                ScrollViewReader { scroller in
                    ScrollView(.vertical) { rows(items, icons: icons) }
                        .scrollIndicators(.automatic)
                        .frame(maxHeight: MenuMeasure.height(items) - 2 * MenuMeasure.padding)
                        .onChange(of: state.keys.highlighted) { _, id in
                            if let id { scroller.scrollTo(id) }
                        }
                        .onAppear { if let id = state.keys.highlighted { scroller.scrollTo(id) } }
                }
            } else {
                rows(items, icons: icons)
            }
        }
        .frame(minWidth: MenuMeasure.least - 2 * MenuMeasure.padding, maxWidth: MenuMeasure.most - 2 * MenuMeasure.padding, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { if !$0 { state.point(at: nil) } }
    }

    private func rows(_ items: [MenuItem], icons: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                switch item {
                case let .row(choice): row(choice, icons: icons).id(choice.id)
                case let .head(words): head(words, icons: icons)
                case .separator: separator
                }
            }
        }
    }

    private func row(_ choice: MenuChoice, icons: Bool) -> some View {
        let lit = state.keys.highlighted == choice.id || state.opened == choice.id
        let ink = choice.destructive ? Tint(look.error) : look.text
        return HStack(spacing: MenuMeasure.iconGap) {
            if icons {
                Group {
                    if let icon = choice.icon { Kit.Icon(icon, side: MenuMeasure.icon) } else { Color.clear }
                }
                .frame(width: MenuMeasure.icon, height: MenuMeasure.icon)
                .foregroundStyle(Color(choice.destructive ? ink : lit ? look.text : look.textSecondary))
            }
            Text(choice.title).font(.interface(.label)).foregroundStyle(Color(ink)).lineLimit(1)
            Spacer(minLength: MenuMeasure.shortcutGap)
            if let detail = choice.detail {
                Text(detail).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).lineLimit(1)
            }
            if let shortcut = choice.shortcut {
                Text(shortcut).font(mono.key).foregroundStyle(Color(look.textTertiary))
            } else if choice.checked {
                Kit.Icon(.symbol(.check), side: MenuMeasure.check).foregroundStyle(Color(look.text))
            } else if choice.submenu != nil {
                Kit.Icon(.symbol(.chevronTrailing), side: MenuMeasure.chevron).foregroundStyle(Color(look.textTertiary))
            }
        }
        .padding(.horizontal, MenuMeasure.edge)
        .frame(height: MenuMeasure.row)
        .background(RoundedRectangle(cornerRadius: Look.Corner.control).fill(lit && choice.enabled ? Color(look.fillChosen) : .clear))
        .opacity(choice.enabled ? 1 : Look.dim)
        .contentShape(Rectangle())
        .onHover { over in
            if over { state.rest(on: choice) }
        }
        .onTapGesture { state.choose(choice) }
        .tip(choice.offBecause)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(choice.title)
        .accessibilityValue(choice.checked ? KitWords.checked : choice.detail ?? "")
        .accessibilityHint(choice.offBecause ?? "")
        .accessibilityAddTraits(choice.enabled ? .isButton : [])
        .accessibilityIdentifier(choice.id)
    }

    private func head(_ words: String, icons: Bool) -> some View {
        Text(words)
            .font(.interface(TextStyle.small.weighted(.medium)))
            .foregroundStyle(Color(look.textTertiary))
            .padding(.leading, MenuMeasure.textStart(icons: icons))
            .frame(height: MenuMeasure.head, alignment: .center)
            .accessibilityAddTraits(.isHeader)
    }

    private var separator: some View {
        Hairline(.across).padding(.vertical, (MenuMeasure.divider - Look.hairline) / 2)
    }

    private func filter(icons _: Bool) -> some View {
        HStack(spacing: FieldSize.gap) {
            Kit.Icon(.symbol(.lens), side: FieldSize.mark).foregroundStyle(Color(look.textTertiary))
            Text(state.keys.filter.isEmpty ? KitWords.filter : state.keys.filter)
                .font(.interface(.label))
                .foregroundStyle(Color(state.keys.filter.isEmpty ? look.textTertiary : look.text))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MenuMeasure.edge)
        .frame(height: FieldSize.small.height)
    }
}

public extension KitWords {
    static let checked = "Chosen"
}
