/// The device Sail runs on, as its words name it: the one place that says "this Mac", "Touch ID",
/// "macOS" or "System Settings", and their iPhone and iPad twins. Which iPhone or iPad, and whether
/// it unlocks with Face ID or Touch ID, only UIKit and LocalAuthentication can tell, so the app
/// passes its device in and the kit imports neither.
public enum Device: Equatable, Sendable {
    case mac
    case iPhone(Unlock)
    case iPad(Unlock)

    /// What confirms a passkey on the device.
    public enum Unlock: Equatable, Sendable {
        case touchID, faceID
    }

    /// "Mac", "iPhone" or "iPad".
    public var name: String {
        switch self {
        case .mac: "Mac"
        case .iPhone: "iPhone"
        case .iPad: "iPad"
        }
    }

    /// "this Mac", within a sentence.
    public var this: String {
        "this \(name)"
    }

    /// "This Mac", opening a sentence or a row.
    public var thisAtStart: String {
        "This \(name)"
    }

    /// Where else the person is, a client of theirs of a kind no one knows: "another Mac", as a
    /// Mac always said it; "another device" on an iPhone or an iPad, whose person most likely has a
    /// Mac too.
    public var another: String {
        self == .mac ? "another Mac" : "another device"
    }

    /// Where the person's other client is, within a sentence: "in another window or on another
    /// Mac"; "on another device" on an iPhone or an iPad, as only a Mac has windows of Sail's.
    public var elsewhere: String {
        self == .mac ? "in another window or on \(another)" : "on \(another)"
    }

    /// The person's other client: "your other window or Mac"; "your other device" on an iPhone or
    /// an iPad.
    public var yourOther: String {
        self == .mac ? "your other window or Mac" : "your other device"
    }

    /// What a workspace does while the person is away, within a sentence: "keep going when you
    /// close the lid" on a Mac; "keep going" on an iPhone or an iPad, which has no lid to close.
    public var keepGoing: String {
        self == .mac ? "keep going when you close the lid" : "keep going"
    }

    /// Whether Sail runs shells on the device itself, in its own terminal host: a Mac's alone.
    public var hasLocalShells: Bool {
        self == .mac
    }

    /// "Touch ID" or "Face ID". Every Mac is said to have Touch ID, as the Mac's words always said.
    public var unlock: String {
        switch self {
        case .mac, .iPhone(.touchID), .iPad(.touchID): "Touch ID"
        case .iPhone(.faceID), .iPad(.faceID): "Face ID"
        }
    }

    /// The system's name: "macOS", "iOS" or "iPadOS".
    public var system: String {
        switch self {
        case .mac: "macOS"
        case .iPhone: "iOS"
        case .iPad: "iPadOS"
        }
    }

    /// Where the person turns things on: "System Settings" on a Mac, "Settings" otherwise.
    public var settings: String {
        self == .mac ? "System Settings" : "Settings"
    }
}
