import AppKit
import SailAPI
import SailLook

/// A thread's task as its header's ⋯ and words say it: its stage and who claimed it, nil while the thread is off the board or
/// its stage is one the app does not know; what the person may do with it (``TaskOffer``), on ⋯'s menu; and the word of a write of it
/// under way.
public struct ThreadTask: Equatable, Sendable {
    public let said: String?
    public let offers: [TaskOffer]
    public let busy: String?

    public init(said: String?, offers: [TaskOffer], busy: String? = nil) {
        self.said = said
        self.offers = offers
        self.busy = busy
    }

    /// What the header line says of it: the write under way's word while one is, else its stage and claimant.
    public var words: String? {
        busy ?? said
    }
}

extension ThreadPart {
    /// Its button's icon in the thread's header: the terminal's, and the folder for Files; none for the conversation, which always shows.
    package var icon: KitIcon? {
        switch self {
        case .conversation: nil
        case .terminal: .symbol(.terminals)
        case .files: .symbol(.folder)
        }
    }

    /// The key that opens or closes its drawer, View ▸ Show Terminal and Show Files: ⌥⌘T and ⌥⌘F; and how it is said.
    package var keys: (key: String, modifiers: NSEvent.ModifierFlags, said: String)? {
        let key: String
        switch self {
        case .conversation: return nil
        case .terminal: key = "t"
        case .files: key = "f"
        }
        return (key, [.option, .command], Shortcut.said(key, option: true, command: true) ?? "")
    }
}
