import Foundation

/// The name the app gives what it creates, so that what it shows at once is the same object when
/// the server confirms it, and a command sent again creates nothing twice. Keep the id with the
/// thing it names and send it again as it was; the server refuses it with another body. The
/// server takes `[A-Za-z0-9._-]{1,64}`, and a made id is a UUID's text, which is.
public struct ClientID: Hashable, Sendable, Codable, RawRepresentable {
    public let rawValue: String

    /// A new name, for what is created now.
    public init() {
        rawValue = UUID().uuidString.lowercased()
    }

    /// A name made before, as it was kept.
    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var text = encoder.singleValueContainer()
        try text.encode(rawValue)
    }
}
