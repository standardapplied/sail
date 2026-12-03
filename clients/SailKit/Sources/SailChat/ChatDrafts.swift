import Foundation
import SailAPI

/// What a person typed in each chat and did not send, and the words a send gave back while the
/// chat was not shown, kept in a device's defaults with the account's other local state: a chat
/// opened again, after a relaunch too, holds them. They are one person's at one control plane:
/// signing out removes them, and so does anyone else signing in.
public struct ChatDrafts {
    public static let kind = "sail.drafts"

    public struct Draft: Codable, Equatable, Sendable {
        /// What the person typed.
        public var typed: String
        /// The words given back while the chat was away, oldest first, and why where known.
        public var notSent: String
        public var reason: String?

        public init(typed: String = "", notSent: String = "", reason: String? = nil) {
            self.typed = typed
            self.notSent = notSent
            self.reason = reason
        }

        /// What the chat box holds: the words not sent before what was typed since.
        public var words: String {
            [notSent, typed].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    private struct Kept: Codable {
        var owner: String
        var drafts: [String: Draft]
    }

    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func draft(of chat: String, for person: WorkspacesModel.Person) -> Draft? {
        kept(for: person).drafts[chat]
    }

    /// `typed` is what chat's box holds now, every word in it the person's to send: none, the
    /// chat keeps nothing.
    public func keep(_ typed: String, of chat: String, for person: WorkspacesModel.Person) {
        change(chat, for: person) { $0 = typed.isEmpty ? nil : Draft(typed: typed) }
    }

    /// `words` were not sent for `reason` while the chat was away: they stand before what was
    /// typed there, and the chat says so when it is next shown.
    public func giveBack(_ words: String, because reason: String?, to chat: String, for person: WorkspacesModel.Person) {
        change(chat, for: person) { $0 = Draft(typed: $0?.typed ?? "", notSent: words, reason: reason) }
    }

    /// No one is signed in: nothing of theirs stays.
    public func forget() {
        defaults.removeObject(forKey: Self.kind)
    }

    private func kept(for person: WorkspacesModel.Person) -> Kept {
        let owner = person.key(Self.kind)
        guard let data = defaults.data(forKey: Self.kind), let kept = try? JSONDecoder().decode(Kept.self, from: data), kept.owner == owner else { return Kept(owner: owner, drafts: [:]) }
        return kept
    }

    private func change(_ chat: String, for person: WorkspacesModel.Person, _ edit: (inout Draft?) -> Void) {
        var kept = kept(for: person)
        edit(&kept.drafts[chat])
        defaults.set(try? JSONEncoder().encode(kept), forKey: Self.kind)
    }
}
