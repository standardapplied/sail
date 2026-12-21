import SailTouchLook
import SwiftUI

/// The detail beside a list while nothing is open: one quiet line, as a feature's own empty detail replaces.
public struct NothingOpen: View {
    @Environment(\.look) private var look

    public init() {}

    public var body: some View {
        Text("Nothing open")
            .sailText(.body)
            .foregroundStyle(Color(look.textSecondary))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(look.surface).ignoresSafeArea())
    }
}
