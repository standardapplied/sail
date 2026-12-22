import SailSurface

extension TerminalView {
    /// Lets `gate` decide when this view's screen first shows (``FirstShowGate``): the frames it asks for are drawn here, and each frame
    /// drawn is told to it, first as the frame that shows the screen where the show was decided before it, then as the screen's output
    /// since. A redraw is noticed on the frame that drew it, which is why the show waits for the frame after: that one reads the screen
    /// as it stands once the redraw reached it.
    func decide(_ gate: FirstShowGate) {
        gate.wantsFrame = { [weak self] in self?.needFrame() }
        onDrawn = { [weak gate] in
            gate?.drawn()
            gate?.output()
        }
    }
}
