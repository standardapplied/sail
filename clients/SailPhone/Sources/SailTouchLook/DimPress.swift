import SailDesign
import SwiftUI

/// A press that dims what it presses while a finger is down, as the system's bar items do: for what is not a row (a bar's head, a
/// card that stands on its own well), where a fill under it would read as a row. A list's row takes ``RowPress``.
public struct DimPress: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? Look.dim : 1)
    }
}
