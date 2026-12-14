import AppKit
import SailAPI
import SailControls
import SailLook

/// A thread's header bar over its conversation, as the owner chose it ("D"): its glyph, its title, its task's quiet words, the
/// owner's Terminal and Files and ⋯, in every state of the approved sheet (off the board; on it, unclaimed; in progress with Ada's
/// agent working; needing the person; waiting on Grace; done; someone else's thread; its owner's with no computer yet, its buttons on; narrow; right
/// to left); then restricted, a long title, at its least, a write of the task under way, Files open and its button under the
/// pointer, signed out, its channel's agents paused; and the header of the pane beside the conversation, beside it with Close and in its place with Back, its
/// thread's computer made from v4 while v5 is current (rule 16), and the two headers side by side as the thread lays them.
@MainActor
extension GalleryEntry {
    static let threadHeader = GalleryEntry(name: "thread-header", title: "Thread header", columns: 2, specimens: threadHeaders)

    /// The widths it is shown at: the approved sheet's, and its narrow one, where the task's words have given way.
    static let threadWide = 640.0, threadNarrow = 380.0
    static let maxi = "maxi"
    static let longThread = "Move the billing consumers to the event stream, one at a time, behind the rollout flag"
    static let upload = "Fix the flaky upload test"

    static func threadHeaders(look: Look, mono: LabelFont) -> [Specimen] {
        let owner = ThreadHeaderFacts(title: upload, parts: ThreadPart.offered(owner: true))
        let member = ThreadHeaderFacts(title: upload)
        let locked = ThreadHeaderFacts(title: "Q4 pricing for Acme", restricted: true, parts: ThreadPart.offered(owner: true))
        let long = ThreadHeaderFacts(title: longThread, restricted: true, parts: ThreadPart.offered(owner: true))
        let ada = BoardWords.staged(.inProgress, claimant: "Ada"), offered: [TaskOffer] = [.moveToReview, .moveToDone, .release]
        func header(_ facts: ThreadHeaderFacts, _ state: ThreadState, stage: TaskStage?, task: ThreadTask?, off: ThreadPartsOff?, open: ThreadPart?) -> ThreadHeader {
            let made = ThreadHeader(facts, status: Status(state, stage: stage), look: look, mono: mono)
            made.task = task
            made.off = off
            made.open = open
            return made
        }
        func bar(
            _ label: String, _ state: ThreadState = .quiet, facts: ThreadHeaderFacts = owner, stage: TaskStage? = nil, task: ThreadTask? = ThreadTask(said: nil, offers: [.addToBoard]),
            off: ThreadPartsOff? = nil, open: ThreadPart? = nil, pose: Pose = Pose(), put: @escaping @MainActor (ThreadHeader) -> Void = { _ in }
        ) -> Specimen {
            let made = header(facts, state, stage: stage, task: task, off: off, open: open)
            let size = NSSize(width: pose.width ?? threadWide, height: ThreadHeaderMeasure.height)
            made.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: made, size: size, rightToLeft: pose.rightToLeft) { _ in
                made.layoutSubtreeIfNeeded()
                put(made)
            }
        }
        func side(_ label: String, _ part: ThreadPart, inPlace: Bool, standing: TemplateStanding? = nil, pose: Pose = Pose()) -> Specimen {
            let made = ThreadSideHeader(ThreadPart.offered(owner: true).filter { $0 != .conversation }, part: part, inPlace: inPlace, look: look)
            made.standing = standing
            let size = NSSize(width: pose.width ?? 360, height: ThreadHeaderMeasure.height)
            made.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: made, size: size, rightToLeft: pose.rightToLeft) { _ in made.layoutSubtreeIfNeeded() }
        }
        func both(_ label: String, rightToLeft: Bool = false) -> Specimen {
            let thread = header(owner, .working, stage: .inProgress, task: ThreadTask(said: ada, offers: offered), off: nil, open: .files)
            let beside = ThreadSideHeader([.terminal, .files], part: .files, look: look)
            let row = Beside(thread, beside, look: look)
            let size = NSSize(width: 2 * threadWide, height: ThreadHeaderMeasure.height)
            row.frame = NSRect(origin: .zero, size: size)
            return Specimen(label: label, view: row, size: size, rightToLeft: rightToLeft) { _ in row.layoutSubtreeIfNeeded() }
        }
        let least = header(long, .needsYou, stage: .inProgress, task: ThreadTask(said: ada, offers: offered), off: nil, open: nil).least
        return [
            bar("off the board"),
            bar("on the board, unclaimed", stage: .ready, task: ThreadTask(said: BoardWords.staged(.ready, claimant: nil), offers: [.claim, .moveToDone, .drop, .takeOff])),
            bar("in progress, Ada; her agent working", .working, stage: .inProgress, task: ThreadTask(said: ada, offers: offered)),
            bar("needs you", .needsYou, stage: .inProgress, task: ThreadTask(said: ada, offers: offered)),
            bar("waits on Grace", .waiting(on: "Grace"), stage: .inReview, task: ThreadTask(said: BoardWords.staged(.inReview, claimant: "Ada"), offers: [.moveToDone, .sendBack])),
            bar("done", .done, stage: .done, task: ThreadTask(said: BoardWords.staged(.done, claimant: nil), offers: [.reopen])),
            bar("someone else's: no Terminal or Files", .working, facts: member, stage: .inProgress, task: ThreadTask(said: ada, offers: [])),
            bar("its owner's, no computer yet", stage: .ready, task: ThreadTask(said: BoardWords.staged(.ready, claimant: nil), offers: [.claim])),
            bar("its owner's, signed out", stage: .ready, task: ThreadTask(said: BoardWords.staged(.ready, claimant: nil), offers: []), off: .notConnected(ChannelConnection.signedOut.said)),
            bar("its channel's agents paused", .paused, stage: .inProgress, task: ThreadTask(said: ada, offers: offered)),
            bar("narrow: the task's words give way", .working, stage: .inProgress, task: ThreadTask(said: ada, offers: offered), pose: Pose(width: threadNarrow)),
            bar("right to left", .working, stage: .inProgress, task: ThreadTask(said: ada, offers: offered), pose: Pose(rightToLeft: true)),
            bar("dropped", stage: .dropped, task: ThreadTask(said: BoardWords.staged(.dropped, claimant: nil), offers: [.reopen, .takeOff])),
            bar("restricted", .working, facts: locked, stage: .inProgress, task: ThreadTask(said: ada, offers: offered)),
            bar("a long title, cut", .needsYou, facts: long, stage: .inProgress, task: ThreadTask(said: ada, offers: offered)),
            bar("least", .needsYou, facts: long, stage: .inProgress, task: ThreadTask(said: ada, offers: offered), pose: Pose(width: least)),
            bar("a claim under way", stage: .ready, task: ThreadTask(said: BoardWords.staged(.ready, claimant: nil), offers: [.claim], busy: TaskOffer.claim.busy)),
            bar("Files open beside the conversation", .working, stage: .inProgress, task: ThreadTask(said: ada, offers: offered), open: .files),
            bar("Terminal under the pointer", .working, stage: .inProgress, task: ThreadTask(said: ada, offers: offered)) { header in
                header.openers.first.map { Hover.put(over: $0.button, true) }
            },
            bar("right to left, narrow", .needsYou, stage: .inProgress, task: ThreadTask(said: ada, offers: offered), pose: Pose(width: threadNarrow, rightToLeft: true)),
            side("the pane beside: Files, with Close", .files, inPlace: false),
            side("in the conversation's place: Terminal, with Back", .terminal, inPlace: true),
            side("the pane beside, right to left", .files, inPlace: false, pose: Pose(rightToLeft: true)),
            side("in its place, right to left", .terminal, inPlace: true, pose: Pose(rightToLeft: true)),
            side("its computer made from v4, v5 current", .files, inPlace: false, standing: .behind(own: "v4", current: "v5")),
            side("made from v4, in its place, right to left", .terminal, inPlace: true, standing: .behind(own: "v4", current: "v5"), pose: Pose(rightToLeft: true)),
            both("the thread's header and the pane's, side by side"),
            both("side by side, right to left", rightToLeft: true),
        ]
    }
}

/// A thread's header and the header of the pane beside its conversation, side by side as the thread lays them: half each, the
/// pane's at the trailing side with a hairline down its edge.
@MainActor
private final class Beside: NSView {
    let thread: NSView, side: NSView, look: Look

    init(_ thread: NSView, _ side: NSView, look: Look) {
        self.thread = thread
        self.side = side
        self.look = look
        super.init(frame: .zero)
        addSubview(thread)
        addSubview(side)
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
        let half = (Double(bounds.width) / 2).rounded(), height = Double(bounds.height), mirrored = userInterfaceLayoutDirection == .rightToLeft
        thread.frame = NSRect(x: mirrored ? half : 0, y: 0, width: half, height: height)
        side.frame = NSRect(x: mirrored ? 0 : half, y: 0, width: Double(bounds.width) - half, height: height)
    }

    override func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        let half = (Double(bounds.width) / 2).rounded()
        NSRect(x: userInterfaceLayoutDirection == .rightToLeft ? half - Look.hairline : half, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }
}
