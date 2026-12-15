import Foundation

/// The form a session takes: a terminal, or a chat.
public enum SessionForm: String, CaseIterable, Codable, Sendable {
    case terminal, chat
}
