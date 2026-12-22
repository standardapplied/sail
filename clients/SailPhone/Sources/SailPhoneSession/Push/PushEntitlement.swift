import Foundation
import SailAPI

/// Whether this build may take pushes, and from which APNs: what the build was signed with, as its embedded provisioning profile says
/// (a build signed for a device carries it, with the entitlement only where the profile has the Push capability). A build with no
/// profile (the App Store's, TestFlight's) is signed for production pushes. The simulator takes none.
enum PushEntitlement {
    static let isSimulator: Bool = {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }()

    /// The APNs the build's token is of: nil where the profile has no `aps-environment`, or on the simulator, so no token can be made
    /// and nothing is asked of the system for one.
    static func environment(profile: Data?, simulator: Bool = isSimulator) -> PushEnvironment? {
        guard !simulator else { return nil }
        guard let profile else { return .production }
        guard let plist = plist(in: profile),
              let entitlements = (try? PropertyListSerialization.propertyList(from: plist, format: nil)) as? [String: Any],
              let held = entitlements["Entitlements"] as? [String: Any], let word = held["aps-environment"] as? String else { return nil }
        return PushEnvironment(rawValue: word)
    }

    /// The build's own profile, nil where it carries none.
    static func embeddedProfile(in bundle: Bundle = .main) -> Data? {
        bundle.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
    }

    /// The property list inside a profile, which is signed (CMS): the XML between its first `<?xml` and its last `</plist>`.
    private static func plist(in profile: Data) -> Data? {
        guard let start = profile.range(of: Data("<?xml".utf8)), let end = profile.range(of: Data("</plist>".utf8), options: .backwards),
              start.lowerBound < end.upperBound else { return nil }
        return profile[start.lowerBound ..< end.upperBound]
    }
}

/// This install's name for the server's list of devices: made once, kept with the app's own defaults (so a fresh install is a new
/// device), and nothing about the phone or the person.
enum PushDeviceID {
    static let key = "sh.standardapplied.sail.push.device"

    /// The id kept in `defaults`, made if there is none: 1 to 128 of `A-Z a-z 0-9 . _ -`, as the server takes.
    static func kept(in defaults: UserDefaults) -> String {
        if let held = defaults.string(forKey: key), isValid(held) { return held }
        let made = UUID().uuidString.lowercased()
        defaults.set(made, forKey: key)
        return made
    }

    static func isValid(_ id: String) -> Bool {
        (1 ... 128).contains(id.utf8.count) && id.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0" ... "9").contains($0) || "._-".unicodeScalars.contains($0)) }
    }
}
