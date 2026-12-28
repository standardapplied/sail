import SailDesign
import SailTouchLook
import SwiftUI

/// The sizes of a button at a row's end: drawn as tall as a regular control (taller as Dynamic Type grows its words), so the row's name
/// reads before it, and pressed anywhere in
/// a box of the bar's height round it, the 44 pt a finger needs; its words a cluster's gap after the spinner it shows while busy.
public enum RowButtonMeasure {
    public static let height = Look.Size.controlRegular
    public static let touch = Look.Size.bar
    public static let padding = Look.Space.m
    /// The least room above and below its words inside its edge, as they grow past its height.
    public static let wordsInset = Look.Space.xs
    /// The room above and below what it draws that is still its own to press.
    public static var inset: Double {
        (touch - height) / 2
    }
}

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

/// How a ``RowButton`` is drawn; a row that needs its own label (a spinner of its own, words that change) takes the style alone.
/// Inside a pressable row it answers its own touch and the row shows no press.
public struct RowButtonStyle: ButtonStyle {
    let look: Look
    @Environment(\.isEnabled) private var isEnabled

    public init(look: Look) {
        self.look = look
    }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Look.Corner.control)
        configuration.label
            .sailText(.small.weighted(.medium))
            .foregroundStyle(Color(look.text))
            .tint(Color(look.textSecondary))
            .padding(.horizontal, RowButtonMeasure.padding)
            // At least a regular control's height, taller as Dynamic Type grows its words, which never leave its edge.
            .padding(.vertical, RowButtonMeasure.wordsInset)
            .frame(minHeight: RowButtonMeasure.height)
            .background(configuration.isPressed ? Color(look.fillPressed) : .clear, in: shape)
            .overlay { shape.strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline) }
            .opacity(isEnabled ? 1 : Look.dim)
            // The 44 pt a finger needs, round what is drawn: pressed in it, not drawn.
            .padding(.vertical, RowButtonMeasure.inset)
            .frame(minWidth: RowButtonMeasure.touch)
            .contentShape(Rectangle())
            .claimsTouch()
    }
}
