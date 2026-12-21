import AppKit
import SailControls
import SailLook
import SailPanels
import SwiftUI

/// A thread's conversation while the thread is read (DESIGN-SYSTEM.md section 3.6, Loading): the kit's loader of two message
/// shapes (``Kit/Loader``) at the conversation's foot in the chat's column, room kept under them for the line a slow read adds, where its newest lines will stand, over the conversation
/// and never inside it, so the conversation's first layout and its scroll are its own. Its wait follows the loading rules
/// (``LoadingWait``): once the thread is read, the loader fades out over `fast` and, where it showed, the conversation fades in
/// over `fast` in its place; read before ``Look/Timing/skeletonDelay``, nothing fades.
@MainActor
final class ThreadLoader: NSView {
    static let identifier = "thread.loader"
    /// The shapes it draws: a short message and a longer one.
    static let rows: [SkeletonRow] = [.message(lines: 2), .message(lines: 3)]

    var look: Look {
        didSet { if look != oldValue { hosting?.rootView = root } }
    }

    /// The clock its wait is timed on: the pane's.
    var clock: @MainActor () -> Date = { Date() }
    private var hosting: NSHostingView<AnyView>?
    private var wait: LoadingWait?
    /// How long the conversation took to fade in when the last wait ended, nil when it took its place at once: what the last
    /// hand-over was, which outlives the animation itself.
    private(set) var arrival: Double?

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    /// Whether the thread shown is being read now. Its read coming in ends the wait: the loader leaves, and `conversation` fades in
    /// where the loader showed.
    func reading(_ on: Bool, conversation: NSView) {
        let now = clock().timeIntervalSinceReferenceDate
        if on {
            guard wait == nil else { return }
            wait = LoadingWait(began: now)
            let made = NSHostingView(rootView: root)
            made.sizingOptions = []
            addSubview(made)
            hosting = made
            needsLayout = true
            return
        }
        guard var ended = wait else { return }
        ended.end(at: now)
        wait = nil
        let leaving = hosting
        hosting = nil
        arrival = ended.arrival
        guard let fade = ended.arrival else {
            leaving?.removeFromSuperview()
            return
        }
        conversation.wantsLayer = true
        let arrives = CABasicAnimation(keyPath: "opacity")
        arrives.fromValue = 0
        arrives.toValue = 1
        arrives.duration = fade
        arrives.timingFunction = Motion.mechanical
        conversation.layer?.add(arrives, forKey: Self.arrivalKey)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fade
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            leaving?.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { leaving?.removeFromSuperview() }
        }
    }

    /// Whether it draws anything: the thread is being read, or its loader is still fading out.
    var stands: Bool {
        !subviews.isEmpty
    }

    /// Its frame for a conversation standing in `body`, the chat's column of it at its foot.
    func place(in body: NSRect) {
        let column = ChatColumn(pane: Double(body.width)), height = SkeletonMeasure.height(of: Self.rows) + SkeletonMeasure.slowLine
        let top = Double(body.maxY) - ThreadConversation.bottom - height
        let placed = NSRect(x: Double(body.minX) + column.start, y: max(Double(body.minY) + ThreadConversation.top, top), width: column.width, height: height)
        if frame != placed { frame = placed }
    }

    /// It takes no click, scroll or drag: they reach the conversation under it.
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        for view in subviews where view.frame != bounds {
            view.frame = bounds
        }
    }

    private var root: AnyView {
        AnyView(
            Kit.Loader(Self.rows, waitsOn: PanelWords.waitingForServer, said: PanelWords.loading, identifier: Self.identifier)
                .frame(maxHeight: .infinity, alignment: .top)
                .environment(\.look, look)
        )
    }

    static let arrivalKey = "arrival"
}
