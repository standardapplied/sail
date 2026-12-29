import SailDesign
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

/// How a ``RowButton`` is drawn; a row that needs its own label (a spinner of its own, words that change) takes the style alone.
/// Its fill answers as the finger lands and lets go over `fast`. Inside a pressable row it answers its own touch and the row shows
/// no press.
public struct RowButtonStyle: ButtonStyle {
    let look: Look
    @Environment(\.isEnabled) private var isEnabled

    public init(look: Look) {
        self.look = look
    }

    public func makeBody(configuration: Configuration) -> some View {
        FingerPress(pressed: configuration.isPressed) { shows, release in
            let shape = RoundedRectangle(cornerRadius: Look.Corner.control)
            configuration.label
                .sailText(.small.weighted(.medium))
                .foregroundStyle(Color(look.text))
                .tint(Color(look.textSecondary))
                .padding(.horizontal, RowButtonMeasure.padding)
                // At least a regular control's height, taller as Dynamic Type grows its words, which never leave its edge.
                .padding(.vertical, RowButtonMeasure.wordsInset)
                .frame(minHeight: RowButtonMeasure.height)
                .background { shape.fill(shows ? Color(look.fillPressed) : .clear).animation(release, value: shows) }
                .overlay { shape.strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline) }
                .opacity(isEnabled ? 1 : Look.dim)
                // The 44 pt a finger needs, round what is drawn: pressed in it, not drawn.
                .padding(.vertical, RowButtonMeasure.inset)
                .frame(minWidth: RowButtonMeasure.touch)
                .contentShape(Rectangle())
        }
    }
}
