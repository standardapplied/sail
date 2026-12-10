import AppKit
import SailControls
import SailLook

/// A thread's header bar over its pane: the owner's, with the switch between its parts, and
/// everyone else's, without; in each state, restricted, a long title, narrow down to its least,
/// right to left.
@MainActor
extension GalleryEntry {
    static let threadHeader = GalleryEntry(name: "thread-header", title: "Thread header", columns: 2, specimens: threadHeaders)

    /// The widths it is shown at: the pane's, and narrow, where the state stands as its mark alone.
    static let threadWide = 640.0, threadNarrow = 440.0
    static let longThread = "Move the billing consumers to the event stream, one at a time, behind the rollout flag"

    static func threadHeaders(look: Look, mono _: LabelFont) -> [Specimen] {
        let owner = ThreadHeaderFacts(title: "Fix the flaky upload test", parts: ThreadPart.offered(owner: true))
        let member = ThreadHeaderFacts(title: "Fix the flaky upload test")
        let locked = ThreadHeaderFacts(title: "Q4 pricing for Acme", restricted: true, parts: ThreadPart.offered(owner: true))
        let long = ThreadHeaderFacts(title: longThread, restricted: true, parts: ThreadPart.offered(owner: true))
        func bar(_ label: String, _ facts: ThreadHeaderFacts, _ state: ThreadState = .quiet, chosen: ThreadPart = .conversation, pose: Pose = Pose(), put: @escaping @MainActor (ThreadHeader) -> Void = { _ in }) -> Specimen {
            threadHeader(label, facts, state, chosen: chosen, look: look, pose: pose, put: put)
        }
        let least = ThreadHeader(long, state: .needsYou, look: look) { _ in }.least
        return [
            bar("the owner's, its conversation", owner),
            bar("the owner's, its terminal", owner, chosen: .terminal),
            bar("the owner's, its files", owner, chosen: .files),
            bar("a part under the pointer", owner) { header in header.parts.map { Hover.put(over: $0, at: NSPoint(x: $0.rects[2].midX, y: $0.rects[2].midY)) } },
            bar("anyone else's: no switch", member),
            bar("anyone else's, working", member, .working),
            bar("working", owner, .working),
            bar("needs you", owner, .needsYou),
            bar("waits on someone", owner, state(ThreadState.Facts(askTo: "grace"))),
            bar("paused", owner, .paused),
            bar("done", owner, .done),
            bar("restricted", locked, .working),
            bar("overflow", long, .needsYou),
            bar("narrow: the state's mark alone", long, .needsYou, pose: Pose(width: threadNarrow)),
            bar("least", long, .needsYou, pose: Pose(width: least)),
            bar("least, anyone else's", ThreadHeaderFacts(title: longThread, restricted: true), .waiting(on: "Maximiliana"), pose: Pose(width: headerLeast)),
            bar("right to left", long, .needsYou, chosen: .files, pose: Pose(rightToLeft: true)),
            bar("right to left, narrow", long, .working, pose: Pose(width: threadNarrow, rightToLeft: true)),
            bar("right to left, least", long, .needsYou, pose: Pose(width: least, rightToLeft: true)),
        ]
    }

    static func threadHeader(
        _ label: String, _ facts: ThreadHeaderFacts, _ state: ThreadState, chosen: ThreadPart, look: Look, pose: Pose, put: @escaping @MainActor (ThreadHeader) -> Void
    ) -> Specimen {
        let header = ThreadHeader(facts, state: state, chosen: chosen, look: look) { _ in }
        let size = NSSize(width: pose.width ?? threadWide, height: ThreadHeaderMeasure.height)
        header.frame = NSRect(origin: .zero, size: size)
        return Specimen(label: label, view: header, size: size, rightToLeft: pose.rightToLeft) { _ in
            header.layoutSubtreeIfNeeded()
            put(header)
        }
    }
}
