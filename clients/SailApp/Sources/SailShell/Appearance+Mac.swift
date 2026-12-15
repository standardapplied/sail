import AppKit
import SailAPI

extension Appearance {
    /// The app's appearance for this choice: Auto is none of its own, the Mac's.
    package var appearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .auto: nil
        }
    }
}

