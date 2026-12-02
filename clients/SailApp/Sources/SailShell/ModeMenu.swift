import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook

/// The composer's mode control (4g): the mode in force in the person's words on a pop-up button
/// that opens the chat box's picker: the chat's own modes, each with the harness's own name for it
/// and what it does, the one in force checked. It changes only between turns: dimmed while one is
/// open, its tooltip saying why. Where the chat's modes could not be read it says so, its picker
/// offering Try Again.
@MainActor
final class ModeMenu: NSObject {
    let button: SailButton
    /// Told its button was pressed: its picker opens, or closes.
    var onOpen: @MainActor () -> Void = {}
    var onChoose: @MainActor (String) -> Void = { _ in }
    var onRetry: @MainActor () -> Void = {}
    private var shown: (modes: [AgentMode], mode: String, unread: Bool)?

    init(ink: ChatInk) {
        button = SailButton("", kind: .quiet, size: ComposerView.control, popUp: true, look: ink.look, target: nil, action: nil)
        super.init()
        button.target = self
        button.action = #selector(pressed)
    }

    /// `modes`, `mode` in force, offered while `changes`; nothing while the chat has no modes;
    /// `unread`, that they could not be read, with Try Again.
    func show(_ modes: [AgentMode], mode: String, changes: Bool, unread: Bool) {
        button.isEnabled = changes || unread
        button.why = changes || unread ? nil : ChatWords.modeWaits
        shown = (modes, mode, unread)
        button.title = unread ? ChatWords.modesUnread : modes.first { $0.mode == mode }?.label ?? mode
    }

    /// The modes it offers; none while the chat has none.
    var offers: [AgentMode] {
        shown?.modes ?? []
    }

    /// Whether it shows: the chat has modes, or they could not be read.
    var shows: Bool {
        !offers.isEmpty || shown?.unread == true
    }

    /// What its picker lists: the modes, or Try Again alone where they could not be read.
    var items: [Picker.Item] {
        guard shown?.unread != true else { return [Picker.Item(MenuRow.Content(ChatWords.tryAgain))] }
        return offers.map { Picker.Item(MenuRow.Content($0.label, detail: $0.mode, about: $0.about.isEmpty ? nil : $0.about, current: $0.mode == shown?.mode)) }
    }

    /// The row at `index` of ``items`` chosen.
    func choose(_ index: Int) {
        guard shown?.unread != true else { return onRetry() }
        guard offers.indices.contains(index) else { return }
        onChoose(offers[index].mode)
    }

    @objc func pressed() {
        onOpen()
    }
}
