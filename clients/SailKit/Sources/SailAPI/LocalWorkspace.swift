/// A folder on this Mac listed as a workspace: opening it opens a shell there. Home is `~`.
///
/// The value alone, which the shared ``Workbench`` calls a Mac's tabs by, builds everywhere; only
/// ``LocalWorkspaces``, a Mac's, makes one, so on iOS there is none. Its words are in
/// LocalWorkspaces.swift, with the Mac's.
public struct LocalWorkspace: Hashable, Sendable {
    /// Whether its folder is there for Sail, as last looked.
    public enum Presence: Hashable, Sendable {
        /// There as last looked, or not looked at yet: one inside a folder macOS guards is found
        /// until it is opened (``LocalWorkspaces/open(_:)``), so a shell is started in it only once
        /// opening it says it is there, never on a row's found alone.
        case found
        /// Gone: moved, deleted, or on a disk that is out.
        case notFound
        /// There, but Sail may not read it: `folder` is the one macOS asks about ("Documents"), and
        /// `privacy` whether this Mac's privacy keeps Sail out, which Settings may change, rather
        /// than the folder's own permissions. Its shells still open.
        case mayNotRead(String, privacy: Bool)
    }

    /// What its page offers.
    public enum Offer: Hashable, Sendable {
        case newShell, chooseFolder, remove, openSettings
    }

    /// Its folder, as listed: the workspace's identity.
    public let path: String
    /// Its name as the panel says it: Home for `~`, else the folder's name as Finder shows it, with
    /// as many of its parents before it as tell it from another of that name ("work/app").
    public let name: String
    /// Its folder as a person reads it, under the home from it ("~/workspace/sail"), else whole.
    public let shownPath: String
    public let isHome: Bool
    public let presence: Presence

    /// What its page offers: New Shell while its folder is there, with Open Settings while this
    /// Mac's privacy keeps Sail out; while gone, Choose Folder and Remove, and Home neither.
    public var offers: [Offer] {
        switch presence {
        case .found: [.newShell]
        case let .mayNotRead(_, privacy): privacy ? [.newShell, .openSettings] : [.newShell]
        case .notFound: isHome ? [] : [.chooseFolder, .remove]
        }
    }

    /// The workspace of `workspaces`, Home first, that a shell opened in `folder` is in: the deepest
    /// one holding it, else the first; nil when there are none.
    public static func holder(of folder: String, in workspaces: [LocalWorkspace]) -> LocalWorkspace? {
        workspaces.filter { folder == $0.path || folder.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count } ?? workspaces.first
    }
}
