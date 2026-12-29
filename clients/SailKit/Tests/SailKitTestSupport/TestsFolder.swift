import Foundation

/// The kit's `Tests` folder, where the goldens and the fixtures are read from: the checkout this
/// was built in, or, where `SAIL_KIT_TESTS` names one, that folder. A build made on one machine and
/// run on another (CI's drive: built on one runner, driven on another, whose checkout is elsewhere)
/// is told where this machine's checkout holds them.
enum TestsFolder {
    static let url = ProcessInfo.processInfo.environment["SAIL_KIT_TESTS"].map { URL(filePath: $0) }
        ?? URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
}
