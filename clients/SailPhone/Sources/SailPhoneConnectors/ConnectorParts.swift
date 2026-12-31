import SailPanels
import SailTouchLook
import SwiftUI

extension View {
    /// A connector's sign-in as it is felt (DESIGN-SYSTEM.md section 3.7, Haptics): done as it signs in, refused as its words appear.
    func feels(_ stage: ConnectorSignIn.Stage) -> some View {
        haptic(.done, trigger: stage) { _, now in
            if case .done = now { true } else { false }
        }
        .haptic(.refused, trigger: stage) { _, now in
            if case .refused = now { true } else { false }
        }
    }
}
