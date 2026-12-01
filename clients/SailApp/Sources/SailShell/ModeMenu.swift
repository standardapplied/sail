import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook

/// The composer's mode control (4g): the mode in force in the person's words, a pop-up of the
/// chat's own modes, each with what it does and the harness's own name for it, the one in force
/// checked. It changes only between turns: dimmed while one is open, its tooltip saying why. Where
/// the chat's modes could not be read it says so, its menu offering Try Again.
@MainActor
final class ModeMenu: NSObject {
    let button: SailButton
    var onChoose: @MainActor (String) -> Void = { _ in }
    var onRetry: @MainActor () -> Void = {}
    private var shown: (modes: [AgentMode], mode: String, unread: Bool)?
    private let ink: ChatInk

    init(ink: ChatInk) {
        self.ink = ink
        button = SailButton("", kind: .quiet, size: .small, popUp: true, look: ink.look, target: MenuOpener.shared, action: #selector(MenuOpener.open(_:)))
        super.init()
    }

    /// `modes`, `mode` in force, offered while `changes`; nothing while the chat has no modes;
    /// `unread`, that they could not be read, with Try Again.
    func show(_ modes: [AgentMode], mode: String, changes: Bool, unread: Bool) {
        button.isEnabled = changes || unread
        button.why = changes || unread ? nil : ChatWords.modeWaits
        guard shown.map({ $0.modes != modes || $0.mode != mode || $0.unread != unread }) ?? true else { return }
        shown = (modes, mode, unread)
        guard !unread else { return showUnread() }
        button.title = modes.first { $0.mode == mode }?.label ?? mode
        let menu = NSMenu()
        for each in modes {
            let item = NSMenuItem(title: each.label, action: #selector(chose(_:)), keyEquivalent: "")
            let title = NSMutableAttributedString(string: each.label + "  ", attributes: [.font: NSFont.menuFont(ofSize: 13)])
            title.append(NSAttributedString(string: each.mode, attributes: [.font: ink.codeFont(11), .foregroundColor: NSColor(ink.look.textTertiary)]))
            item.attributedTitle = title
            item.subtitle = each.about
            item.target = self
            item.representedObject = each.mode
            item.state = each.mode == mode ? .on : .off
            menu.addItem(item)
        }
        button.menu = menu
    }

    private func showUnread() {
        button.title = ChatWords.modesUnread
        let menu = NSMenu(), again = NSMenuItem(title: ChatWords.tryAgain, action: #selector(retry), keyEquivalent: "")
        again.target = self
        menu.addItem(again)
        button.menu = menu
    }

    /// The modes it offers; none while the chat has none.
    var offers: [AgentMode] {
        shown?.modes ?? []
    }

    /// Whether it shows: the chat has modes, or they could not be read.
    var shows: Bool {
        !offers.isEmpty || shown?.unread == true
    }

    @objc func retry() {
        onRetry()
    }

    @objc func chose(_ item: NSMenuItem) {
        guard let mode = item.representedObject as? String else { return }
        onChoose(mode)
    }
}
