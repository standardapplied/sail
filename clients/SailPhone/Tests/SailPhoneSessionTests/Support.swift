import Foundation
import SailAPI
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

enum Support {
    /// The server's goldens in the source tree, as the Mac's tests read them.
    static let goldens = DemoGoldens(
        root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "SailKit/Tests/Goldens")
    )

    /// Waits, yielding, until `condition` holds or `seconds` pass.
    @MainActor
    static func eventually(_ seconds: Double = 10, _ condition: @MainActor () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
