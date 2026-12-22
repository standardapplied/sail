import SwiftUI
import UIKit

/// The corner the display rounds to, as UIKit resolves a full-screen view's corner concentric with its window: the drawer's page
/// keeps it, so at rest its corners are the display's own and unseen, and pushed aside it is a card shaped as the phone is. A
/// display with square corners gives 0. Lay it over the whole screen (`ignoresSafeArea`); it draws nothing and takes no touch.
struct DisplayCorner: UIViewRepresentable {
    let found: @MainActor (Double) -> Void

    func makeUIView(context: Context) -> Probe {
        Probe(found: found)
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.found = found
    }

    final class Probe: UIView {
        var found: @MainActor (Double) -> Void
        private var said: Double?

        init(found: @escaping @MainActor (Double) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            cornerConfiguration = .corners(radius: .containerConcentric())
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let radius = effectiveRadius(corner: .topLeft)
            guard radius != said else { return }
            said = radius
            // Told after this layout, so the view that keeps it does not change state while it is laid out.
            Task { @MainActor [found] in found(radius) }
        }
    }
}
