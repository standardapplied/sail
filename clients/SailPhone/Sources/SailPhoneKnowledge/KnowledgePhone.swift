import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTouchEditor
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
    /// A Markdown file's editor opens as rich text or as Markdown text, whatever was chosen last.
    public var mode: MarkdownMode?
    /// The editor selects the first of these words once it opens.
    public var select: String?
    /// The editor opens with its text styles' menu up, its link sheet asked, or its More menu up.
    public var styles = false
    public var linking = false
    public var moreMenu = false
    /// A version's page asks its restore once it is read, or sends it as though asked and confirmed.
    public var restoreAsked = false
    public var restores = false
    /// A version's notice of someone else's change, its restore refused, opens See their change as it shows.
    public var seesChange = false
    /// A table's page opens with its Add row sheet up, these values typed in its fields, and Add pressed where `rowAdds`.
    public var addsRow = false
    public var rowTyped: [String] = []
    public var rowAdds = false
    /// A file's page opens with its rename asked, this name typed, and Rename pressed where `renames`.
    public var renameTyped: String?
    public var renames = false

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
/// channel's); a folder over it; a file; what changed in it; its history and a version of it; its editor, and a new file's. Every page hears the stream's changes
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
            case let .history(file):
                return AnyView(KnowledgeHistoryScreen(hub: hub, file: file, reach: reach))
            case let .version(file, version):
                return AnyView(KnowledgeDiffScreen(hub: hub, file: file.id, path: file.path, from: version.from, to: version.to, version: (file, version), launch: launch))
            case let .edit(scope, file, path):
                return AnyView(KnowledgeEditScreen(session: context.session, hub: hub, scope: scope, file: file, path: path, person: context.me.person.id, launch: launch))
            }
        }
    }
}
