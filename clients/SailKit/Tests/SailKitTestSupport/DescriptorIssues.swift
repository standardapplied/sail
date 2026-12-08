import Foundation
import SailTerminal

/// Where a descriptor issue ``DescriptorWatch`` finds in a test run goes: to the standard error,
/// each line led by `descriptor-watch: `, which `scripts/suites` fails the run on. This module is
/// linked into the drives too, and an app cannot load the testing library, so it records no test
/// issue.
enum DescriptorIssues {
    private static let installed: Bool = {
        DescriptorWatch.current?.report { issue in
            let lines = issue.split(separator: "\n", omittingEmptySubsequences: false).map { "descriptor-watch: \($0)\n" }.joined()
            FileHandle.standardError.write(Data(lines.utf8))
        }
        return true
    }()

    static func failTests() {
        _ = installed
    }
}
