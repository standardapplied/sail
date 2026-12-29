import SailKitTestSupport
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

    /// Waits until `condition` holds, for `seconds` of turns at most (``Turns``).
    @MainActor
    static func eventually(_ seconds: Double = 10, _ condition: @MainActor () -> Bool) async -> Bool {
        await Turns.until(seconds) { condition() }
    }
}
