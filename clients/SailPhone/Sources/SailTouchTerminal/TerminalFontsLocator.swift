import Foundation
import SailRenderer

/// Where the app's terminal font is: JetBrains Mono's four faces in the bundle's `Fonts`, as `ci/bundle` lays them down, read
/// once.
@MainActor
public enum TerminalFontsLocator {
    public static let shared = Result<TerminalFonts, any Error> {
        try TerminalFonts(directory: Bundle.main.bundleURL.appending(path: "Fonts"))
    }
}
