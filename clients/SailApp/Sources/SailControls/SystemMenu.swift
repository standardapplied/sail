import AppKit
import SailAPI
import SailLook

/// The one place a system menu is made: the menu bar, a right-click's menu and a row's. Every
/// `NSMenu` and `NSMenuItem` of the app comes from here, so each is built alike and `ci/rules`'
/// `menus` holds everywhere else.
@MainActor
package enum SystemMenu {
    /// An item saying `title`, sending `action` to `target` (nil, to the responder chain), on `key`
    /// with `modifiers`.
    package static func item(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, action: Selector?, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        return item
    }

    /// `item` out of sight, its key still answered.
    package static func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    /// A menu of `items` named `title`.
    package static func menu(_ title: String = "", _ items: [NSMenuItem] = []) -> NSMenu {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        return menu
    }

    /// A menu of `groups`, a separator between each two that hold an item.
    package static func menu(groups: [[NSMenuItem]]) -> NSMenu {
        menu("", groups.filter { !$0.isEmpty }.enumerated().flatMap { index, group in index == 0 ? group : [.separator()] + group })
    }

    /// The item that holds a menu of `items` named `title`: a menu of the bar, or a submenu.
    package static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let holder = item(title, action: nil)
        holder.submenu = menu(title, items)
        return holder
    }
}

/// A row's menu, its actions in order with a separator before each group: a destructive one
/// (Delete, Remove) in the look's error ink, in the highlight's own text colour while it is
/// highlighted, where red on the selection reads badly, and in the disabled ink while it cannot
/// be done, as AppKit greys no title that carries its own colour. The menu is AppKit's, so its
/// highlight is the accent the bundle declares (the ink, the look's focus), or the one a person chose in
/// System Settings; its words are always its action's, set whole each time, since clearing an
/// attributed title clears the title with it.
@MainActor
package final class RowMenu: NSMenu, NSMenuDelegate {
    private let ink: NSColor

    package init(_ actions: [SailList.Action], look: Look) {
        ink = NSColor(Tint(look.error))
        super.init(title: "")
        delegate = self
        for action in actions {
            if action.startsGroup, !items.isEmpty { addItem(.separator()) }
            let run = Run(action)
            let entry = SystemMenu.item(action.title, key: action.key, modifiers: action.modifiers, action: #selector(Run.go(_:)), target: run)
            entry.representedObject = run
            addItem(entry)
        }
        paint(highlighted: nil)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("a row's menu is made from its actions")
    }

    private func paint(highlighted: NSMenuItem?) {
        for item in items {
            guard let action = (item.representedObject as? Run)?.action else { continue }
            if let named = action.named { item.title = named() }
            guard action.destructive else { continue }
            let colour = !action.enabled() ? NSColor.disabledControlTextColor : item === highlighted ? NSColor.selectedMenuItemTextColor : ink
            item.attributedTitle = NSAttributedString(string: action.title, attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: colour])
        }
    }

    package func menu(_: NSMenu, willHighlight item: NSMenuItem?) {
        paint(highlighted: item)
    }

    /// Opened again, as a row's ⋯ opens the one menu it keeps, it starts at rest: it may have
    /// closed with an item highlighted and no word that the highlight went.
    package func menuWillOpen(_: NSMenu) {
        paint(highlighted: nil)
    }
}

/// Opens a menu 2 pt under a button's box: the menu the button carries from the box's leading
/// corner, as a pop-up does, or a menu given from its trailing corner; either laid out in the
/// button's direction, so right to left the corners are mirrored.
@MainActor
package final class MenuOpener: NSObject {
    package static let shared = MenuOpener()

    /// AppKit hangs a popped-up menu by its first item, not its edge, so the menu's own top padding
    /// (5 pt, as the mockup's native menu has it) stands above the location given. AppKit says this
    /// padding nowhere a program can read it; the drive's real click on ⋯ checks the menu's edge on
    /// screen, so a macOS that changes it fails there.
    static let menuPadding = MenuMeasure.systemPadding

    @objc package func open(_ sender: NSButton) {
        sender.menu?.userInterfaceLayoutDirection = sender.userInterfaceLayoutDirection
        sender.menu?.popUp(positioning: nil, at: Self.corner(under: sender), in: sender)
    }

    /// Where the menu's first item goes: under the box's leading corner, so that the menu's edge is
    /// 4 pt under the box, as a popover hangs.
    package static func corner(under button: NSView) -> NSPoint {
        let box = button.bounds, insets = button.alignmentRectInsets, below = Look.Space.xs + menuPadding
        let bottom = button.isFlipped ? Double(box.maxY) - Double(insets.bottom) + below : Double(box.minY) + Double(insets.bottom) - below
        let leading = button.userInterfaceLayoutDirection == .rightToLeft ? Double(box.maxX) - Double(insets.right) : Double(box.minX) + Double(insets.left)
        return NSPoint(x: leading, y: bottom)
    }

    /// Hangs `menu` from `button`'s trailing corner, for a button at a window's trailing edge: a
    /// menu hung from its leading corner there runs past a screen the window fills, and macOS
    /// moves it.
    package static func open(_ menu: NSMenu, fromTrailingCornerOf button: NSView) {
        menu.userInterfaceLayoutDirection = button.userInterfaceLayoutDirection
        menu.popUp(positioning: nil, at: trailingCorner(under: button, menuWidth: Double(menu.size.width)), in: button)
    }

    /// Where a menu `menuWidth` wide goes so that its trailing edge is the box's and its edge 4 pt
    /// under it: AppKit places a menu by its leading corner, its right one right to left.
    package static func trailingCorner(under button: NSView, menuWidth: Double) -> NSPoint {
        let box = button.bounds, insets = button.alignmentRectInsets
        let x = button.userInterfaceLayoutDirection == .rightToLeft ? Double(box.minX) + Double(insets.left) + menuWidth : Double(box.maxX) - Double(insets.right) - menuWidth
        return NSPoint(x: x, y: corner(under: button).y)
    }
}
