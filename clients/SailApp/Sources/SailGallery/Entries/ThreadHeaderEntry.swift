import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// A thread's header line over its conversation: its glyph and what it is doing in words, its agent's state, its task and its agent,
/// in every state of the approved sheet (off the board; on it, unclaimed; in progress with Ada's agent working; needing the person;
/// waiting on Grace; done; restricted, its lock after the words; a write of the task under way; a long line cut; right to left).
/// Then the drawers' headers: Files with Close; Terminal with Expand and Close, and Collapse while it fills the canvas; each in the
/// conversation's place with Back; its thread's computer made from v4 while v5 is current (rule 16); and right to left. Then the
/// thread's controls in the band: Files and Terminal, Terminal held while its drawer shows, both off while signed out, and ⋯ in
/// flight while a write of the task is under way; someone else's, ⋯ alone; and the computer's items on ⋯ to its owner.
@MainActor
extension GalleryEntry {
    static let threadHeader = GalleryEntry(name: "thread-header", title: "Thread header", columns: 2, specimens: threadHeaders)

    /// The widths it is shown at: the approved sheet's, and its narrow one, where the words are cut.
    static let threadWide = 640.0, threadNarrow = 380.0
    static let maxi = "maxi"
    static let longThread = "Move the billing consumers to the event stream, one at a time, behind the rollout flag"
    static let upload = "Fix the flaky upload test"

    static func threadHeaders(look: Look, mono: LabelFont) -> [Specimen] {
        let owner = ThreadHeaderFacts(title: upload, parts: ThreadPart.offered(owner: true))
        let locked = ThreadHeaderFacts(title: "Q4 pricing for Acme", restricted: true, parts: ThreadPart.offered(owner: true))
        let ada = BoardWords.staged(.inProgress, claimant: "Ada"), agent = ChannelWords.agent("Claude", for: "Ada")
        func line(_ label: String, _ state: ThreadState = .quiet, facts: ThreadHeaderFacts = owner, stage: TaskStage? = nil, said: [String?], pose: Pose = Pose()) -> Specimen {
            let made = ThreadHeader(facts, status: Status(state, stage: stage), look: look, mono: mono)
            made.said = ([Status(state, stage: nil)?.said] + said).compactMap(\.self).joined(separator: " · ")
            let size = NSSize(width: pose.width ?? threadWide, height: ThreadHeaderMeasure.height)
            made.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: made, size: size, rightToLeft: pose.rightToLeft) { _ in made.layoutSubtreeIfNeeded() }
        }
        func drawer(_ label: String, _ part: ThreadPart, inPlace: Bool = false, expanded: Bool = false, standing: TemplateStanding? = nil, pose: Pose = Pose()) -> Specimen {
            let made = DrawerHeader(part, inPlace: inPlace, look: look)
            made.expanded = expanded
            made.standing = standing
            let size = NSSize(width: pose.width ?? 360, height: ThreadHeaderMeasure.height)
            made.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: made, size: size, rightToLeft: pose.rightToLeft) { _ in made.layoutSubtreeIfNeeded() }
        }
        func band(_ label: String, drawers: [ThreadPart] = [.terminal, .files], shown: Set<ThreadPart> = [], off: ThreadPartsOff? = nil, task: ThreadTask?, rightToLeft: Bool = false) -> Specimen {
            let made = ThreadActions(look: look, mono: mono)
            made.drawers = drawers
            made.shown = shown
            made.off = off
            made.task = task
            let row = ButtonRow(made.buttons)
            let size = NSSize(width: 160, height: ThreadHeaderMeasure.height)
            row.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: row, size: size, rightToLeft: rightToLeft) { _ in withExtendedLifetime(made) { row.layoutSubtreeIfNeeded() } }
        }
        func menu(_ label: String, _ said: String, tasks: [TaskOffer], computer: [ComputerItem]) -> Specimen {
            let top = Words.wrapping(said)
            top.attributedStringValue = Draw.text(said, .interface(.small), look.textSecondary)
            let actions = TaskOffer.actions(tasks) { _ in } + ComputerItem.actions(computer, after: !tasks.isEmpty) { _ in }
            let view = MenuSpecimen(top, height: TextStyle<TextFace.Sans>.small.lineHeight, actions: actions, look: look)
            return Specimen(label: label, view: view, size: view.size)
        }
        let offered: [TaskOffer] = [.moveToReview, .moveToDone, .release]
        return [
            line("off the board, its agent", said: [agent]),
            line("on the board, unclaimed", stage: .ready, said: [BoardWords.staged(.ready, claimant: nil), agent]),
            line("in progress, Ada; her agent working", .working, stage: .inProgress, said: [ada, agent]),
            line("needs you", .needsYou, stage: .inProgress, said: [ada, agent]),
            line("waits on Grace", .waiting(on: "Grace"), stage: .inReview, said: [BoardWords.staged(.inReview, claimant: "Ada"), agent]),
            line("done", .done, stage: .done, said: [BoardWords.staged(.done, claimant: nil)]),
            line("restricted: its lock after the words", .working, facts: locked, stage: .inProgress, said: [ada, agent]),
            line("a claim under way", stage: .ready, said: [TaskOffer.claim.busy, agent]),
            line("narrow: the words cut", .working, stage: .inProgress, said: [ada, agent], pose: Pose(width: threadNarrow)),
            line("right to left", .working, stage: .inProgress, said: [ada, agent], pose: Pose(rightToLeft: true)),
            line("a long line, restricted, narrow", .needsYou, facts: ThreadHeaderFacts(title: longThread, restricted: true), stage: .inProgress, said: [ada, agent], pose: Pose(width: threadNarrow)),
            drawer("Files beside the conversation, with Close", .files),
            drawer("Terminal beside it: Expand and Close", .terminal),
            drawer("Terminal filling the canvas: Collapse, held", .terminal, expanded: true),
            drawer("Files in the conversation's place, with Back", .files, inPlace: true),
            drawer("Terminal in its place: Back and Expand", .terminal, inPlace: true),
            drawer("its computer made from v4, v5 current", .terminal, standing: .behind(own: "v4", current: "v5")),
            drawer("right to left, made from v4", .files, standing: .behind(own: "v4", current: "v5"), pose: Pose(rightToLeft: true)),
            drawer("Terminal in its place, right to left", .terminal, inPlace: true, pose: Pose(rightToLeft: true)),
            band("the band: Files, Terminal, ⋯", task: ThreadTask(said: ada, offers: offered)),
            band("Terminal's drawer open: held", shown: [.terminal], task: ThreadTask(said: ada, offers: offered)),
            band("signed out: off, Files open to close", shown: [.files], off: .notConnected(ChannelConnection.signedOut.said), task: ThreadTask(said: ada, offers: [])),
            band("a claim under way: ⋯ in flight", task: ThreadTask(said: nil, offers: [.claim], busy: TaskOffer.claim.busy)),
            band("someone else's: ⋯ alone", drawers: [], task: ThreadTask(said: ada, offers: [.claim])),
            band("right to left", shown: [.files], task: ThreadTask(said: ada, offers: offered), rightToLeft: true),
            menu("⋯, its computer running: Stop computer", "⋯, its computer running", tasks: offered, computer: [ComputerItem(.stop)]),
            menu("⋯, its computer stopped: Delete computer", "⋯, its computer stopped", tasks: offered, computer: [ComputerItem(.delete)]),
            menu("⋯ off the board, a stop under way", "⋯ while it stops", tasks: [.addToBoard], computer: [ComputerItem(.stop, enabled: false)]),
        ]
    }
}

/// Buttons in a row, as the band lays its trailing group: small, a cluster's gap apart, centred in the row, from its trailing end,
/// mirrored right to left.
@MainActor
private final class ButtonRow: NSView {
    let buttons: [SailButton]

    init(_ buttons: [SailButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        for button in buttons {
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        let side = Look.Size.controlSmall, gap = Look.Space.xs, rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        var x = Double(bounds.width) - WindowBand.gap - Double(buttons.count) * side - Double(max(buttons.count - 1, 0)) * gap
        for button in buttons {
            let box = NSRect(x: rightToLeft ? Double(bounds.width) - x - side : x, y: (Double(bounds.height) - side) / 2, width: side, height: side)
            button.frame = button.frame(forAlignmentRect: box)
            x += side + gap
        }
    }
}
