import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SwiftUI

/// What the one who composes the app asks Knowledge's pages to open with, for the demo's frames. The app itself asks nothing.
public struct KnowledgeLaunch: Equatable, Sendable {
    /// The Knowledge page opens with its title's card up.
    public var menu = false
    /// The Knowledge page opens searching these words.
    public var search: String?
    /// The Knowledge page opens with New file's name asked, these words typed, and Create pressed where `creates`.
    public var newName: String?
    public var creates = false
    /// The editor opens with these words in place of the file's, and presses Save as it shows where `saves`.
    public var typed: String?
    public var saves = false
    /// A file's page opens with its delete asked.
    public var deleting = false
    /// A table opens scrolled to its last column.
    public var tableScrolled = false
    /// The editor, told of someone else's write, presses its check again (the replace is asked).
    public var replaces = false
    /// A file's page asks its next window once its first is read, and stands at its foot.
    public var readsMore = false

    public init(
        menu: Bool = false, search: String? = nil, newName: String? = nil, creates: Bool = false, typed: String? = nil, saves: Bool = false,
        deleting: Bool = false, tableScrolled: Bool = false
    ) {
        self.menu = menu
        self.search = search
        self.newName = newName
        self.creates = creates
        self.typed = typed
        self.saves = saves
        self.deleting = deleting
        self.tableScrolled = tableScrolled
    }
}

/// Knowledge on the phone (WIRE.md 4zu): a scope's folders and files, pushed from the drawer (the company's) or a channel's menu (the
/// channel's); a folder over it; a file; what changed in it; its raw editor, and a new file's. Every page hears the stream's changes
/// through one ``KnowledgeHub``.
public enum KnowledgePhone {
    @MainActor
    public static func install(into destinations: inout LiveScreens.Destinations, hub: KnowledgeHub, launch: KnowledgeLaunch = KnowledgeLaunch()) {
        destinations.knowledge = { place, context in
            let reach = KnowledgeReach(role: context.me.person.role)
            switch place {
            case let .folder(scope, prefix):
                return AnyView(KnowledgeFolderScreen(session: context.session, hub: hub, scope: scope, prefix: prefix, reach: reach, launch: launch))
            case let .file(scope, id):
                return AnyView(KnowledgeFileScreen(session: context.session, hub: hub, scope: scope, id: id, reach: reach, launch: launch))
            case let .diff(file, path, from, to):
                return AnyView(KnowledgeDiffScreen(hub: hub, file: file, path: path, from: from, to: to))
            case let .edit(scope, file, path):
                return AnyView(KnowledgeEditScreen(session: context.session, hub: hub, scope: scope, file: file, path: path, launch: launch))
            }
        }
    }
}

/// A scope's Knowledge page, the same page the drawer pushes, for a place that draws it itself rather than pushing
/// `.knowledge(.top(scope))`: the channel's menu hook, which the lead wires with ``PhoneComposition``'s hub. Nothing in this slice
/// draws it.
public struct KnowledgeScreen: View {
    let session: PhoneSession
    let hub: KnowledgeHub
    let scope: KnowledgeScope

    public init(session: PhoneSession, hub: KnowledgeHub, scope: KnowledgeScope) {
        self.session = session
        self.hub = hub
        self.scope = scope
    }

    public var body: some View {
        KnowledgeFolderScreen(
            session: session, hub: hub, scope: scope, prefix: "", reach: KnowledgeReach(role: session.store.me?.person.role), launch: KnowledgeLaunch()
        )
    }
}
