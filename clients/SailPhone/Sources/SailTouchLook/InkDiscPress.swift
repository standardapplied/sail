import SailDesign
import SwiftUI

/// The ink disc pressed: `inverse` at rest, `inverse-pressed` while a finger is down, as every primary. The disc is as large as
/// its label, or `side` across at the middle of a larger target (the composer's Send in its 44 pt box); while not `ready` (nothing
/// to send) it stands on the quiet well, as the design's disabled primary.
public struct InkDiscPress: ButtonStyle {
    let side: Double?
    let ready: Bool
    @Environment(\.look) private var look

    public init(side: Double? = nil, ready: Bool = true) {
        self.side = side
        self.ready = ready
    }

    public func makeBody(configuration: Configuration) -> some View {
        FingerPress(pressed: configuration.isPressed) { shows, release in
            configuration.label.background {
                Circle()
                    .fill(Color(fill(pressed: shows)))
                    .frame(width: side.map { CGFloat($0) }, height: side.map { CGFloat($0) })
                    .animation(release, value: shows)
            }
        }
    }

    private func fill(pressed: Bool) -> Tint {
        guard ready else { return look.fillWellStrong }
        return pressed ? look.inversePressed : Tint(look.inverse)
    }
}
