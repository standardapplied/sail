import SailDesign
import SwiftUI

/// The ink disc pressed: `inverse` at rest, `inverse-pressed` while a finger is down, as every primary.
public struct InkDiscPress: ButtonStyle {
    @Environment(\.look) private var look

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color(configuration.isPressed ? look.inversePressed : Tint(look.inverse)), in: Circle())
    }
}
