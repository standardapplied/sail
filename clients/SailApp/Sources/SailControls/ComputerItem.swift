import AppKit
import SailAPI
import SailLook

/// What a thread's owner may do with its computer from the thread (V8 rule 16): stop it while it runs; delete it while it is stopped,
/// once they have seen what Sail finds it would lose.
public enum ComputerOffer: CaseIterable, Equatable, Sendable {
    case stop, delete

    /// Its menu item's words.
    public var title: String {
        switch self {
        case .stop: ComputerWords.stop
        case .delete: ComputerWords.delete
        }
    }

    /// Its menu item's words, off, while it is under way.
    public var busy: String {
        switch self {
        case .stop: ComputerWords.stopping
        case .delete: ComputerWords.deleting
        }
    }
}

/// One of the computer's items on a thread's ⋯: what it offers, and whether it can be chosen now.
public struct ComputerItem: Equatable, Sendable {
    public let offer: ComputerOffer
    public let enabled: Bool

    public init(_ offer: ComputerOffer, enabled: Bool = true) {
        self.offer = offer
        self.enabled = enabled
    }

    /// Its words: what it does, or, off, that it is under way.
    public var title: String {
        enabled ? offer.title : offer.busy
    }

    /// What a thread's owner is offered for its computer: while a stop or delete of it is under way (`ending`), that one alone, off,
    /// saying so; else, while Sail may ask the server for it (`free`: it asks, the thread is read and no start of the computer is
    /// on its way), Stop while the computer runs and Delete while it is stopped; nothing while it has none, starts or failed.
    public static func offered(running: Bool, stopped: Bool, ending: ComputerOffer?, free: Bool) -> [ComputerItem] {
        if let ending { return [ComputerItem(ending, enabled: false)] }
        guard free else { return [] }
        return running ? [ComputerItem(.stop)] : stopped ? [ComputerItem(.delete)] : []
    }

    /// The id its row in a kit menu goes by.
    public var id: String {
        "computer.\(offer)"
    }

    /// `items` as the kit menu's rows, a group of their own under a separator `after` the task's; Delete in the danger's ink; one
    /// under way off, its words saying so.
    public static func items(_ items: [ComputerItem], after: Bool) -> [MenuItem] {
        let rows = items.map { item in MenuItem.row(MenuChoice(item.id, item.title, offBecause: item.enabled ? nil : item.title, destructive: item.offer == .delete)) }
        return (after && !rows.isEmpty ? [.separator] : []) + rows
    }
}
