import AppKit
import Foundation
import SailControls
import SailShell
import SailTerminalView

extension Driver {
    /// The window band's and the rail's steps: where the window is, the destination the rail chooses, the band's controls clicked
    /// as a person clicks them, whether Back and Forward are on, the jump field open and what it lists, the side panel shown or
    /// not, and what holds the keys.
    func performBand(_ step: Step) async -> (Bool, String)? {
        let band = shell.band
        if let parts = step.place {
            let says = await waitUntil(step.seconds ?? 5) { self.placeParts == parts }
            return (says, "the window is at \(placeParts); \(parts) wanted")
        }
        if let name = step.railChosen {
            let chosen = { self.shell.rail.destinations.filter(\.chosen).map(\.destination.rawValue) }
            let says = await waitUntil(step.seconds ?? 5) { chosen() == (name == "none" ? [] : [name]) }
            return (says, "the rail chooses \(chosen()); \(name) wanted")
        }
        if let name = step.bandClick {
            let controls: [String: NSView] = ["sidebar": band.sidebar, "back": band.back, "forward": band.forward, "search": band.line]
            guard let control = controls[name] else { return (false, "the band has no \(name)") }
            band.layoutSubtreeIfNeeded()
            let clicked = await click(control)
            return (clicked, "clicked the band's \(name); the window is at \(placeParts)")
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
            return (clicked, "clicked \(title) in the jump field; the window is at \(placeParts)")
        }
        if step.jumpUnderLine == true {
            let under = { () -> Bool in
                let picker = self.shell.jumpField.picker, line = band.line
                guard picker.isOpen, let window = line.window else { return false }
                let box = picker.popover.frame, at = window.convertToScreen(line.convert(line.bounds, to: nil))
                return abs(Double(box.minX - at.minX)) < 1 && abs(Double(box.width - at.width)) < 1 && box.maxY <= at.minY
            }
            let says = await waitUntil(step.seconds ?? 5) { under() }
            return (says, "the list stands at \(shell.jumpField.picker.popover.frame), the line at \(band.line.window.map { $0.convertToScreen(band.line.convert(band.line.bounds, to: nil)) } ?? .zero)")
        }
        if let name = step.railClick {
            guard let button = Rail.Item(rawValue: name).map(shell.rail.button) ?? Destination(rawValue: name).flatMap(shell.rail.button) else { return (false, "no rail item \(name)") }
            let clicked = await click(button)
            return (clicked, "clicked the rail's \(name); the window shows \(placeSaid)")
        }
        if let away = step.windowAway {
            switch away {
            case "close": shell.window.performClose(nil)
            case "reopen": _ = shell.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            case "key": shell.window.makeKeyAndOrderFront(nil)
            case "hide": NSApp.hide(nil)
            case "unhide": NSApp.unhide(nil)
            case "front":
                NSApp.activate(ignoringOtherApps: true)
                shell.window.makeKeyAndOrderFront(nil)
                let says = await waitUntil(step.seconds ?? 5) { NSApp.isActive && self.shell.window.isKeyWindow }
                return (says, "the app is \(NSApp.isActive ? "" : "not ")active, its window \(shell.window.isKeyWindow ? "" : "not ")key")
            default: return (false, "no way \(away) off screen or back")
            }
            let visible = away == "reopen" || away == "unhide" || away == "key"
            let says = await waitUntil(step.seconds ?? 5) { self.shell.window.isVisible == visible }
            return (says, "the window is \(shell.window.isVisible ? "on" : "off") screen after \(away)")
        }
        if let off = step.channelsOffScreen {
            let channels = shell.channels
            let holds = { channels.offScreen == off && (channels.ages == nil) == off && (!off || self.shell.sessions?.board == nil && self.shell.sessions?.inbox == nil) }
            let says = await waitUntil(step.seconds ?? 5) { holds() }
            return (says, "Channels is \(channels.offScreen ? "off" : "on") screen, its times \(channels.ages == nil ? "stopped" : "said"), its board \(shell.sessions?.board == nil ? "let go" : "held")")
        }
        if let shown = step.sidebarShown {
            let beside = { self.shell.section == .work && !self.shell.channels.isHidden && self.shell.channels.sidePanel.map { !$0.isHidden } == true }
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

    /// Where the window is, as its place's words: "# app", "Fix the flaky upload test"; none while the welcome shows.
    var placeParts: [String] {
        shell.currentPlace.map(shell.words(of:)) ?? []
    }
}
