import AppKit
import SailControls
import SailLook
import SailShell
import SailWorkbench

/// The window's band in the title row, after the window buttons: the sidebar toggle, Back and
/// Forward, and the place line centred over the content past the section's panel; at the app's
/// width and at its least; long words cut; Back and Forward each way; the place line under the
/// pointer; the jump field open with what is typed found, grouped by kind, with the places visited
/// before anything is, and with nothing matching; right to left; an inactive window's.
@MainActor
extension GalleryEntry {
    static let band = GalleryEntry(name: "band", title: "The window's band", columns: 1, specimens: bands)

    /// The app's window as it opens, and its least.
    static let windowWide = 1180.0, windowLeast = Double(ShellApp.leastFrame.width)
    static let uploadPlace = ["# app", "Fix the flaky upload test"]

    static func bands(look: Look, mono: LabelFont) -> [Specimen] {
        let long = ["# billing-and-invoicing-platform-reliability", "Move the billing consumers to the event stream, one at a time, behind the rollout flag"]
        let channels = SidePanel.width.standard
        return [
            bar("at rest: Back, no Forward; the place line over the content past the panel", look: look, mono: mono, panel: channels),
            bar("the least window: the line gives way, then moves along", look: look, mono: mono, width: windowLeast, place: ["Workspaces", "tide"]),
            bar("long words cut at the line's end", look: look, mono: mono, panel: channels, place: long),
            bar("the least window, long words", look: look, mono: mono, width: windowLeast, place: long),
            bar("Back and Forward", look: look, mono: mono, panel: channels, forward: true),
            bar("nothing visited yet: Back and Forward off", look: look, mono: mono, panel: channels, back: false),
            bar("the place line under the pointer", look: look, mono: mono, panel: channels) { Hover.put(over: $0.line, true) },
            jump("the jump field, \"upl\" typed: what matches, by kind", "upl", look: look, mono: mono),
            jump("the jump field, nothing typed: the places visited, newest first", "", look: look, mono: mono),
            jump("the jump field, nothing matching", "quarterly zebra", look: look, mono: mono),
            bar("right to left", look: look, mono: mono, panel: channels, forward: true, rightToLeft: true),
            jump("right to left, the jump field open", "upl", look: look, mono: mono, rightToLeft: true),
            bar("an inactive window: its buttons grey, the band the same", look: look, mono: mono, panel: channels),
        ]
    }

    /// The title row of a window `width` wide saying `place`, the section's panel `panel` wide past
    /// the rail; Back and Forward as given; put in its state by `put` once it stands.
    static func bar(
        _ label: String, look: Look, mono: LabelFont, width: Double = windowWide, panel: Double = 0, place: [String] = uploadPlace, back: Bool = true, forward: Bool = false,
        rightToLeft: Bool = false, put: @escaping @MainActor (WindowBand) -> Void = { _ in }
    ) -> Specimen {
        let frame = ShellFrame(look: look, mono: mono)
        frame.panel = panel
        frame.band.line.parts = place
        frame.band.back.isEnabled = back
        frame.band.forward.isEnabled = forward
        let size = NSSize(width: width, height: ShellApp.titleRow)
        frame.frame = NSRect(origin: .zero, size: size)
        return Specimen(label: label, view: frame, size: size, rightToLeft: rightToLeft) { _ in
            frame.layoutSubtreeIfNeeded()
            put(frame.band)
        }
    }

    /// The band with its place line the jump field, `typed` in it, and under it the list the
    /// field's picker hangs there, as wide as the line: the rows for `typed`, or the places visited.
    static func jump(_ label: String, _ typed: String, look: Look, mono: LabelFont, rightToLeft: Bool = false) -> Specimen {
        let frame = ShellFrame(look: look, mono: mono)
        frame.panel = SidePanel.width.standard
        frame.band.line.parts = uploadPlace
        frame.band.forward.isEnabled = false
        frame.band.line.editing = true
        frame.band.line.field.stringValue = typed
        let found = typed.isEmpty ? jumpRecent : Jump.rank(jumpTargets, typed, age: { _ in nil })
        let list = PickerList(look: look, mono: mono)
        list.show(found.isEmpty ? [Picker.Item(JumpField.nothing)] : JumpField.items(found, recent: typed.isEmpty), highlightingOne: true)
        let floating = PopBox(look: look)
        floating.inside.addSubview(list)
        frame.addSubview(floating)
        let box = Picker.size(of: list, width: PlaceLine.least)
        let size = NSSize(width: windowWide, height: ShellApp.titleRow + Picker.gap + Double(box.height) + Popover.room)
        frame.frame = NSRect(origin: .zero, size: size)
        return Specimen(label: label, view: frame, size: size, rightToLeft: rightToLeft) { _ in
            frame.layoutSubtreeIfNeeded()
            let line = frame.band.line.convert(frame.band.line.bounds, to: frame), width = Double(line.width)
            let height = Double(Picker.size(of: list, width: width).height)
            floating.frame = NSRect(x: Double(line.minX), y: Double(line.maxY) + Picker.gap, width: width, height: height)
            list.frame = floating.bounds.insetBy(dx: Popover.padding, dy: Popover.padding)
            list.layoutSubtreeIfNeeded()
        }
    }

    /// The places the jump field can list: the person's channels, threads, workspaces and tabs.
    static var jumpTargets: [JumpTarget] {
        [
            JumpTarget(.channel, "app", place: .channel("app", part: .threads, thread: nil)),
            JumpTarget(.channel, "uploads", place: .channel("uploads", part: .threads, thread: nil)),
            JumpTarget(.channel, "web", place: .channel("web", part: .threads, thread: nil)),
            JumpTarget(.channel, InboxWords.inbox, place: .inbox),
            JumpTarget(.thread, "Fix the flaky upload test", context: "# app", place: .channel("app", part: .threads, thread: "upload")),
            JumpTarget(.thread, "Upload the release notes", context: "# web", place: .channel("web", part: .threads, thread: "notes")),
            JumpTarget(.thread, "Quarterly numbers for Acme", context: "# acme", place: .channel("acme", part: .threads, thread: "acme")),
            JumpTarget(.workspace, "upload-service", place: .workspaces("upload-service")),
            JumpTarget(.workspace, "harbor", place: .workspaces("/Users/ada/harbor")),
            JumpTarget(.tab, "Upload tests", place: .sessions(TabID(2))),
        ]
    }

    /// The places visited before, newest first.
    static var jumpRecent: [JumpTarget] {
        [jumpTargets[6], jumpTargets[3], jumpTargets[8], jumpTargets[2]]
    }
}
