import Foundation
import SailAPI

/// How much disk the local copy may use, which the person can see and change. Eviction keeps what
/// the store holds under it.
public struct Ceiling: Equatable, Sendable {
    public let bytes: Int

    public init(bytes: Int) {
        self.bytes = bytes
    }

    /// What a device starts with: 500 MB on a Mac, 150 MB on a phone or a tablet.
    public static func standard(on device: Device) -> Self {
        switch device {
        case .mac: Self(bytes: 500_000_000)
        case .iPhone, .iPad: Self(bytes: 150_000_000)
        }
    }
}

/// The ceiling the person chose, kept in the defaults: the copy's file goes with Sign Out, their
/// choice does not.
public struct LocalCopyPreferences {
    public static let ceilingKey = "localCopy.ceilingBytes"

    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The chosen ceiling, or `device`'s standard one when none was chosen or the choice is not a
    /// positive number.
    public func ceiling(on device: Device) -> Ceiling {
        let chosen = defaults.integer(forKey: Self.ceilingKey)
        return chosen > 0 ? Ceiling(bytes: chosen) : .standard(on: device)
    }

    public func choose(_ ceiling: Ceiling) {
        defaults.set(ceiling.bytes, forKey: Self.ceilingKey)
    }
}
