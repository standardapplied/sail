import Foundation

/// The device an iPhone registers so the server can push to it (WIRE.md section 4zd), as the server answers a registration. The
/// token itself is never echoed back.
public struct PushDevice: Codable, Equatable, Sendable {
    public let deviceID: String
    public let platform: String
    public let environment: String
    public let app: String
    public let updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case platform, environment, app
        case updatedAt = "updated_at"
    }
}

/// What a registration answers.
public struct PushDeviceRegistered: Codable, Equatable, Sendable {
    public let device: PushDevice
}

/// Which APNs the token is of: the sandbox's for a build signed for development, the production one for any other.
public enum PushEnvironment: String, Codable, Equatable, Sendable {
    case development, production
}

private struct PushDeviceBody: Encodable {
    let platform = "ios"
    let token: String
    let environment: PushEnvironment
    let app: String
}

extension Route {
    package static func device(_ id: String) -> [String] {
        me + ["devices", id]
    }
}

extension Endpoint where Response == PushDeviceRegistered {
    /// This device, by its own id, takes pushes at APNs `token` (64 to 200 lowercase hex digits) in `environment`, for app `app`,
    /// in place of whatever it held; the server moves a token held by another person's device to this one. `id` is 1 to 128 of
    /// `A-Z a-z 0-9 . _ -`. Needs a credential that may write.
    public static func registerDevice(_ id: String, token: String, environment: PushEnvironment, app: String) throws(SailError) -> Self {
        Self(.put, Route.device(id), body: try SailJSON.encode(PushDeviceBody(token: token, environment: environment, app: app)))
    }
}

extension Endpoint where Response == NoContent {
    /// This device takes no more pushes, as the person signs out of it: done whether or not it was registered.
    public static func removeDevice(_ id: String) -> Self {
        Self(.delete, Route.device(id))
    }
}
