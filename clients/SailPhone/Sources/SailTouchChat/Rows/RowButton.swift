import SailDesign
import SailTouchLook
import SwiftUI

/// A button at the end of a sheet's row: Add, Resume, Try again, Ask again, Sign in. One look for all of them, outlined and quiet (a
/// filled button is the ask card's and the Inbox row's alone): the small text, medium, in the ink; a hairline edge in the strong
/// separator round the control's corner; the pressed fill under it while held. While what it asked is on its way it is busy: a small
/// spinner before its words, standing off, not pressed again; its caller's words say the work in progress ("Adding", and to VoiceOver
/// "Signing in to Codex"). Standing off, it is dimmed.
public struct RowButton: View {
    let words: String
    let busy: Bool
    let busyWords: String?
    let action: () -> Void
    @Environment(\.look) private var look

    /// `busyWords` says the work while it is busy ("Adding"), the button kept as wide as the wider of its two lines.
    public init(_ words: String, busy: Bool = false, saying busyWords: String? = nil, action: @escaping () -> Void) {
        self.words = words
        self.busy = busy
        self.busyWords = busyWords
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            BusyLabel(words, busy: busy, saying: busyWords)
        }
        .buttonStyle(RowButtonStyle(look: look))
        .disabled(busy)
    }
}
