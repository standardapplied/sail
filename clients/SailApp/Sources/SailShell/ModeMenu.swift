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
    private var shown = ModeControl([], mode: "", changes: false, unread: false)

    init(ink: ChatInk) {
        button = SailButton("", kind: .quiet, size: ComposerView.control, popUp: true, look: ink.look, target: nil, action: nil)
        super.init()
        button.target = self
        button.action = #selector(pressed)
    }

    /// `modes`, `mode` in force, offered while `changes`; nothing while the chat has no modes;
    /// `unread`, that they could not be read, with Try Again.
    func show(_ modes: [AgentMode], mode: String, changes: Bool, unread: Bool) {
        shown = ModeControl(modes, mode: mode, changes: changes, unread: unread)
        button.isEnabled = shown.enabled
        button.why = shown.why
        button.title = shown.title
    }

    /// The modes it offers; none while the chat has none.
    var offers: [AgentMode] {
        shown.modes
    }

    /// Whether it shows: the chat has modes, or they could not be read.
    var shows: Bool {
        shown.shows
    }

    /// What its picker lists: the modes, or Try Again alone where they could not be read.
    var items: [Picker.Item] {
        shown.rows.map(\.item)
    }

    /// The row at `index` of ``items`` chosen.
    func choose(_ index: Int) {
        switch shown.pick(index) {
        case let .mode(mode)?: onChoose(mode)
        case .retry?: onRetry()
        case nil: break
        }
    }

    @objc func pressed() {
        onOpen()
    }
}

/// The composer's model control: the model in force by its harness's own name for it on a pop-up
/// button that opens the chat box's picker: the models the harness listed for the person's
/// sign-in, each with what the harness says of it, the one in force checked. There only for a
/// harness that lists models, once it listed them. It changes only between turns: dimmed while
/// one is open, its tooltip saying why; a name cut to its room is said whole by its tooltip.
@MainActor
final class ModelMenu: NSObject {
    let button: SailButton
    /// Told its button was pressed: its picker opens, or closes.
    var onOpen: @MainActor () -> Void = {}
    var onChoose: @MainActor (String) -> Void = { _ in }
    private var shown = ModelControl([], model: nil, changes: false)

    init(ink: ChatInk) {
        button = SailButton("", kind: .quiet, size: ComposerView.control, popUp: true, look: ink.look, target: nil, action: nil)
        super.init()
        button.target = self
        button.action = #selector(pressed)
    }

    func show(_ control: ModelControl) {
        shown = control
        button.isEnabled = control.changes
        button.why = control.why
        button.title = control.title
        if control.why == nil { button.tipWhenCut(control.title) } else { button.tooltip?.onlyWhenCut = false }
    }

    /// Whether it shows: the chat's harness listed models.
    var shows: Bool {
        shown.shows
    }

    var items: [Picker.Item] {
        shown.rows.map(\.item)
    }

    /// The row at `index` of ``items`` chosen.
    func choose(_ index: Int) {
        shown.pick(index).map(onChoose)
    }

    @objc func pressed() {
        onOpen()
    }
}

extension ComposerBox.Choice {
    var item: Picker.Item {
        Picker.Item(MenuRow.Content(label, detail: detail, about: about, current: current))
    }
}
