import AppKit
import SailAPI
import SailControls
import SailLook

/// The place line as the jump field: a click on it or ⌘K turns it into a field that lists the places
/// the app holds (``targets``) matching what is typed (``Jump/rank(_:_:age:)``), grouped by kind under
/// their eyebrows, each row leading with its kind's icon, in the kit's ``Picker`` hung under the line
/// and as wide, the keys left with the field. Before anything is typed it lists the places visited
/// most recently (``recent``); typed words matching nothing are said so, with that searching all of
/// Sail comes later, as no search of the server exists. ↑ ↓ move, Return goes, Escape leaves; a click
/// on a row goes, one anywhere else leaves.
///
/// Leaving, the keys go back to what held them before, where it still shows in the window, else to
/// the section's own (``resting``), else to the window. Going, the place is shown first (``onGo``),
/// then the keys are given back so, unless the way there gave them to something shown.
@MainActor
package final class JumpField: NSObject, NSTextFieldDelegate {
    let line: PlaceLine
    package let picker: Picker
    /// Every place it can list: the person's channels and inbox, the threads it holds, their
    /// workspaces and projects, the open tabs.
    var targets: @MainActor () -> [JumpTarget] = { [] }
    /// The places it lists before anything is typed, newest first.
    var recent: @MainActor () -> [JumpTarget] = { [] }
    /// How recently a place was visited, for ties.
    var age: @MainActor (WindowPlace) -> Int? = { _ in nil }
    var onGo: @MainActor (JumpTarget) -> Void = { _ in }
    /// Whether the window can still show a target's place exactly.
    var shows: @MainActor (JumpTarget) -> Bool = { _ in true }
    /// Where the keys rest in the section shown, when what held them is gone.
    var resting: @MainActor () -> NSResponder? = { nil }

    /// What each row listed goes to, in order; nil for the row saying nothing matches.
    package private(set) var listed: [JumpTarget?] = []
    /// What held the keys before it took them, and the selection of the field it was editing.
    private weak var held: NSResponder?
    private var heldSelection: NSRange?
    /// It is the jump field: set before the field shows and cleared before it hides, so the field's
    /// own end of editing, which hiding it or giving the keys away brings, ends nothing twice.
    package private(set) var isOpen = false
    /// The list is being closed on purpose, the field staying.
    private var relisting = false

    init(line: PlaceLine, look: Look, mono: LabelFont) {
        self.line = line
        picker = Picker(look: look, mono: mono)
        super.init()
        picker.side = .under
        picker.onClose = { [weak self] in self?.listClosed() }
        line.field.delegate = self
    }

    package var look: Look {
        get { picker.look }
        set { picker.look = newValue }
    }

    /// The line turned into the field, the keys taken and what held them kept; open already, its
    /// words chosen to be typed over. A window that will not give the field the keys leaves it shut.
    package func open() {
        guard let window = line.window else { return }
        if !isOpen {
            held = KeyHolder.of(window.firstResponder)
            heldSelection = (window.firstResponder as? NSText).flatMap { $0.isFieldEditor ? $0.selectedRange : nil }
            isOpen = true
            line.editing = true
            line.field.stringValue = ""
            line.layoutSubtreeIfNeeded()
        }
        if line.field.currentEditor() == nil { window.makeFirstResponder(line.field) }
        guard line.field.currentEditor() != nil else { return leave() }
        line.field.currentEditor()?.selectAll(nil)
        relist()
    }

    /// The rows for what is typed now.
    package func relist() {
        let query = Jump.typed(line.field.stringValue)
        let found = query.isEmpty ? Array(recent().prefix(Jump.recentMost)) : Jump.rank(targets(), query, age: age)
        guard !found.isEmpty || !query.isEmpty else {
            listed = []
            relisting = true
            defer { relisting = false }
            return picker.close()
        }
        listed = found.isEmpty ? [nil] : found
        let items = found.isEmpty ? [Picker.Item(Self.nothing)] : Self.items(found, recent: query.isEmpty)
        let targets = listed
        picker.width = Double(line.bounds.width)
        picker.open(items, from: line, withKeys: !found.isEmpty, takingKeys: false) { [weak self] index in
            guard targets.indices.contains(index), let target = targets[index] else { return }
            self?.go(to: target)
        }
    }

    /// The one row saying `target` went, which goes nowhere.
    private func sayGone(_ target: JumpTarget) {
        listed = [nil]
        relisting = true
        defer { relisting = false }
        picker.open([Picker.Item(Self.gone(target.title))], from: line, withKeys: false, takingKeys: false) { _ in }
    }

    /// The row saying `title`'s place went.
    package static func gone(_ title: String) -> MenuRow.Content {
        let said = ShellWords.gone(title)
        var row = MenuRow.Content(said.title, lead: .icon(.search), about: said.about)
        row.dimmed = true
        return row
    }

    /// The row saying nothing matches, which goes nowhere.
    package static var nothing: MenuRow.Content {
        var row = MenuRow.Content(ShellWords.nothingMatches, lead: .icon(.search), about: ShellWords.searchLater)
        row.dimmed = true
        return row
    }

    /// `found` as the picker's rows: under one eyebrow, Recent, before anything is typed; else each
    /// kind under its own, in the order ranked.
    package static func items(_ found: [JumpTarget], recent: Bool) -> [Picker.Item] {
        var head: String?
        return found.map { target in
            let wanted = recent ? ShellWords.recent : target.kind.head
            defer { head = wanted }
            return Picker.Item(MenuRow.Content(target.title, lead: .icon(target.icon), detail: target.context), head: wanted == head ? nil : wanted)
        }
    }

    /// The list closed by a click outside it (a control of the band or the rail, which take no
    /// keys, among them) or the window giving up the keys: the field leaves too, once the turn shows
    /// it was no row chosen, whose choice the picker tells after it closes.
    private func listClosed() {
        guard isOpen, !relisting else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, !self.picker.isOpen else { return }
                self.leave()
            }
        }
    }

    /// Goes to `target`; one gone since it was listed (a channel left, a thread removed, a tab
    /// closed) is said in the list's place, the field staying.
    private func go(to target: JumpTarget) {
        guard shows(target) else { return sayGone(target) }
        let window = line.window
        end()
        onGo(target)
        giveKeysBack(in: window)
    }

    /// Escape, or a click away that took no keys: the field left, the keys given back.
    package func leave() {
        let window = line.window
        end()
        giveKeysBack(in: window)
    }

    /// The field gone and its list closed, the keys first taken from it by the window, so hiding it
    /// hands them to no other view; nothing given them yet.
    private func end() {
        guard isOpen else { return }
        isOpen = false
        if let window = line.window, KeyHolder.of(window.firstResponder) === line.field { window.makeFirstResponder(nil) }
        line.editing = false
        picker.close()
        listed = []
    }

    /// The keys back with what held them, if it still shows in `window` (a field's selection as it
    /// was), else the section's own, else the window's; only while nothing shown took them on the
    /// way.
    private func giveKeysBack(in window: NSWindow?) {
        defer {
            held = nil
            heldSelection = nil
        }
        guard let window else { return }
        let holder = KeyHolder.of(window.firstResponder)
        guard holder == nil || holder === window || holder === line.field else { return }
        if let held = held as? NSView, held.window === window, !held.isHiddenOrHasHiddenAncestor, held !== line.field {
            window.makeFirstResponder(held)
            if let heldSelection, let editor = (held as? NSTextField)?.currentEditor() { editor.selectedRange = heldSelection }
        } else if let resting = resting() {
            window.makeFirstResponder(resting)
        } else {
            window.makeFirstResponder(nil)
        }
    }

    package func controlTextDidChange(_: Notification) {
        relist()
    }

    /// A click elsewhere took the keys: the field goes, the keys staying where the click put them.
    package func controlTextDidEndEditing(_: Notification) {
        end()
    }

    package func control(_: NSControl, textView _: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): picker.move(-1)
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): picker.move(1)
        case #selector(NSResponder.insertNewline(_:)): picker.chooseHighlighted()
        case #selector(NSResponder.cancelOperation(_:)): leave()
        default: return false
        }
        return true
    }
}

extension JumpTarget {
    /// The kit's icon its row leads with.
    var icon: LineIcon {
        switch place {
        case .inbox: InboxWords.icon
        case let .channel(_, _, thread): thread == nil ? .channel : .chat
        case let .workspaces(name): name.map { WorkspacesModel.isLocal($0) ? LineIcon.folder : .box } ?? .box
        case .sessions: .terminal
        case .account: .out
        }
    }
}

extension JumpTarget.Kind {
    /// The eyebrow over its rows.
    var head: String {
        switch self {
        case .channel: ShellWords.channels
        case .thread: ShellWords.threads
        case .workspace: ShellWords.workspaces
        case .tab: ShellWords.tabs
        }
    }
}
