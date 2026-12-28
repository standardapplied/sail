import AppKit
import SailAPI
import SailLook

/// What a thread's owner may do with its sandbox from the thread (V8 rule 16): stop it while it runs; delete it while it is stopped,
/// once they have seen what Sail finds it would lose.
public enum SandboxOffer: CaseIterable, Equatable, Sendable {
    case stop, delete

    /// Its menu item's words.
    public var title: String {
        switch self {
        case .stop: SandboxWords.stop
        case .delete: SandboxWords.delete
        }
    }

    /// Its menu item's words, off, while it is under way.
    public var busy: String {
        switch self {
        case .stop: SandboxWords.stopping
        case .delete: SandboxWords.deleting
        }
    }
}

/// One of the sandbox's items on a thread's ⋯: what it offers, and whether it can be chosen now.
public struct SandboxItem: Equatable, Sendable {
    public let offer: SandboxOffer
    public let enabled: Bool

    public init(_ offer: SandboxOffer, enabled: Bool = true) {
        self.offer = offer
        self.enabled = enabled
    }

    /// Its words: what it does, or, off, that it is under way.
    public var title: String {
        enabled ? offer.title : offer.busy
    }

    /// What a thread's owner is offered for its sandbox: while a stop or delete of it is under way (`ending`), that one alone, off,
    /// saying so; else, while Sail may ask the server for it (`free`: it asks, the thread is read and no start of the sandbox is
    /// on its way), Stop while the sandbox runs and Delete while it is stopped; nothing while it has none, starts or failed.
    public static func offered(running: Bool, stopped: Bool, ending: SandboxOffer?, free: Bool) -> [SandboxItem] {
        if let ending { return [SandboxItem(ending, enabled: false)] }
        guard free else { return [] }
        return running ? [SandboxItem(.stop)] : stopped ? [SandboxItem(.delete)] : []
    }

    /// The id its row in a kit menu goes by.
    public var id: String {
        "computer.\(offer)"
    }

    /// `items` as the kit menu's rows, a group of their own under a separator `after` the task's; Delete in the danger's ink; one
    /// under way off, its words saying so.
    public static func items(_ items: [SandboxItem], after: Bool) -> [MenuItem] {
        let rows = items.map { item in MenuItem.row(MenuChoice(item.id, item.title, offBecause: item.enabled ? nil : item.title, destructive: item.offer == .delete)) }
        return (after && !rows.isEmpty ? [.separator] : []) + rows
    }
}
