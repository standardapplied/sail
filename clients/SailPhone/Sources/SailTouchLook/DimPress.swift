import SailDesign
import SwiftUI

/// A press that dims what it presses while a finger is down, as the system's bar items do: for what is drawn by its label alone (an
/// icon, a link's words, a bar's head, a fold's head, a card that stands on its own well), where a fill under it would read as a
/// row. The dim is there as the finger lands and lets go over `fast`. A list's row takes ``RowPress``.
public struct DimPress: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        FingerPress(pressed: configuration.isPressed) { shows, release in
            configuration.label.animation(release) { $0.opacity(shows ? Look.dim : 1) }
        }
    }
}
