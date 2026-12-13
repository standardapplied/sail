import AppKit
import Foundation
import SailControls
import SailShell
import SailTerminalView

extension Driver {
    /// The window band's steps: what its place line says, its controls clicked as a person clicks
    /// them, whether Back and Forward are on, the jump field open and what it lists, the section's
    /// left panel shown or not, and what holds the keys.
    func performBand(_ step: Step) async -> (Bool, String)? {
        let band = shell.band
        if let parts = step.place {
            let says = await waitUntil(step.seconds ?? 5) { band.line.parts == parts }
            return (says, "the place line says \(band.line.parts); \(parts) wanted")
        }
        if let name = step.bandClick {
            let controls: [String: NSView] = ["sidebar": band.sidebar, "back": band.back, "forward": band.forward, "place": band.line]
            guard let control = controls[name] else { return (false, "the band has no \(name)") }
            band.layoutSubtreeIfNeeded()
            let clicked = await click(control)
            return (clicked, "clicked the band's \(name); the place line says \(band.line.parts)")
        }
        if let wanted = step.canGo, wanted.count == 2 {
            let says = await waitUntil(step.seconds ?? 5) { [band.back.isEnabled, band.forward.isEnabled] == wanted }
            return (says, "Back \(band.back.isEnabled ? "on" : "off"), Forward \(band.forward.isEnabled ? "on" : "off"); \(wanted) wanted")
        }
        if let open = step.jumpOpen {
            let says = await waitUntil(step.seconds ?? 5) { self.shell.jumpField.isOpen == open }
            return (says, "the jump field is \(shell.jumpField.isOpen ? "open" : "closed"); \(whereKeysGo)")
        }
        if let titles = step.jumpLists {
            let listed = { self.shell.jumpField.picker.isOpen ? self.shell.jumpField.picker.list.items.map(\.row.title) : [] }
            let says = await waitUntil(step.seconds ?? 5) { Array(listed().prefix(titles.count)) == titles }
            return (says, "the jump field lists \(listed()); \(titles) first wanted")
        }
        if let titles = step.jumpHas {
            let listed = { self.shell.jumpField.picker.isOpen ? self.shell.jumpField.picker.list.items.map(\.row.title) : [] }
            let says = await waitUntil(step.seconds ?? 5) { Set(titles).isSubset(of: listed()) }
            return (says, "the jump field lists \(listed()); \(titles) wanted among them")
        }
        if let title = step.jumpChoose {
            let row = { self.shell.jumpField.picker.isOpen ? self.shell.jumpField.picker.list.rows.first { $0.content.title == title } : nil }
            guard await waitUntil(step.seconds ?? 5, { row() != nil }), let found = row() else {
                return (false, "the jump field lists no \(title): \(shell.jumpField.picker.list.items.map(\.row.title))")
            }
            let clicked = await click(found)
            return (clicked, "clicked \(title) in the jump field; the place line says \(band.line.parts)")
        }
        if let shown = step.sidebarShown {
            let beside = { () -> Bool in
                switch self.shell.section {
                case .channels?: !self.shell.channels.tucked && !self.shell.channels.sidebar.isHidden
                case .workspaces?: self.shell.workspaces.panelBeside
                default: false
                }
            }
            let says = await waitUntil(step.seconds ?? 5) { beside() == shown }
            return (says, "the left panel \(beside() ? "shows" : "does not show") beside the content; the toggle says \(band.sidebar.title)")
        }
        if let holder = step.keysWith {
            let holds = { () -> Bool in
                let window = self.shell.window, held = KeyHolder.of(window.firstResponder)
                switch holder {
                case "terminal": return held is TerminalView
                case "jump": return held === self.shell.band.line.field
                case "threads": return held === self.shell.channels.threads.list
                case "window": return held == nil || held === window
                default: return false
                }
            }
            let says = await waitUntil(step.seconds ?? 5) { holds() }
            return (says, "\(whereKeysGo); \(holder) wanted")
        }
        return nil
    }
}
