import AppKit
import SailAPI
import SailControls
import SailLook
import SystemConfiguration

/// Terminals' side panel (``SidePanel``): Terminals in its title row and New terminal at its end; under it this Mac's name as a head
/// and a two-line row a terminal, its title over where it is and how it ended, its Close on hover and in its menu, the one shown
/// chosen.
@MainActor
package final class TerminalsPanel: SidePanel {
    /// A terminal's row chosen, and whether by the arrow keys, which leave the keys with the list.
    var onTerminal: @MainActor (String, _ byKeys: Bool) -> Void = { _, _ in }
    var onClose: @MainActor (String) -> Void = { _ in }
    var onNewTerminal: @MainActor () -> Void = {}
    /// Whether the choice being acted on came from the keys: a test's own says.
    var byKeys: @MainActor () -> Bool = { NSApp.currentEvent?.type == .keyDown }

    /// New terminal, the title row's action.
    package var newTerminal: SailButton {
        action
    }

    /// The head and the terminals as drawn.
    package private(set) var mac = ""
    package private(set) var rows: [LocalTerminals.Row] = []
    private var drawing = false

    package init(look: Look, mono: LabelFont, defaults: UserDefaults) {
        let adds = SailButton(icon: .plus, label: TerminalsWords.newTerminal, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        super.init(title: TerminalsWords.terminals, action: adds, look: look, mono: mono, defaults: defaults)
        adds.target = self
        adds.action = #selector(askNewTerminal(_:))
        list.onChoose = { [weak self] id in
            guard let self, !drawing, let id else { return }
            onTerminal(id, byKeys())
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Its rows: `mac`'s head, then `rows`, the row `chosen` chosen: only rows that changed are made again.
    package func show(mac: String, _ rows: [LocalTerminals.Row], chosen: String?) {
        if list.entries.isEmpty || mac != self.mac || rows != self.rows {
            let old = Dictionary(self.rows.map { ($0.session, $0) }, uniquingKeysWith: { first, _ in first })
            let changed = Set(rows.filter { row in old[row.session].map { $0 != row } ?? false }.map(\.session))
            drawing = true
            list.apply(items(mac, rows), changed: changed)
            drawing = false
            self.mac = mac
            self.rows = rows
            needsLayout = true
        }
        guard list.chosen != chosen else { return }
        drawing = true
        list.select(chosen)
        drawing = false
    }

    private func items(_ mac: String, _ rows: [LocalTerminals.Row]) -> [SailList.Entry] {
        [.head(mac, count: nil, cut: .byTruncatingTail)] + rows.map { row in
            let close = SailList.Action(TerminalsWords.close, icon: .close) { [weak self] in self?.onClose(row.session) }
            return .item(SailList.Item(
                id: row.session, name: row.title, voice: "\(row.title), \(row.detail)", content: TwoLineRowCell(TwoLineRow(title: row.title, time: "", detail: row.detail), look: self.look),
                actions: [close], height: ShellMeasure.terminalRow
            ))
        }
    }

    @objc private func askNewTerminal(_: Any?) {
        onNewTerminal()
    }

    override func relook() {
        list.recolour(items(mac, rows), look: look)
    }
}

/// What the Terminals place and its rows say, each once.
package enum TerminalsWords {
    package static let terminals = "Terminals", newTerminal = "New terminal", close = ThreadWords.close
    /// The place with no terminal, and one whose listing failed, with what it offers.
    package static let none = "No terminals on this Mac", unreached = "Sail can’t reach this Mac’s terminals"
    /// A terminal whose end the host did not confirm offers these.
    package static let endAgain = "End again", closeAnyway = "Close anyway"
    /// The head of this Mac's terminals: this Mac as its person knows it, its name in System Settings read as it is now, never
    /// asked of the network, else its host name.
    package static var mac: String {
        LocalWords.macName(computer: SCDynamicStoreCopyComputerName(nil, nil) as String?, host: TerminalsView.hostName)
    }
}
