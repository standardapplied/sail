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
        // Counted in turns of 10 ms, not on the wall clock: a process held up (a simulator's font service has stalled a hosted run for
        // minutes) spends none of the wait, so what is waited for still gets its turns once the process runs again.
        for _ in 0 ..< Int(seconds * 100) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
