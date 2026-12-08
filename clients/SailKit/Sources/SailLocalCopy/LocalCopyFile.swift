import Foundation
import SailAPI

/// Where a control plane's copy is kept: one file, in the app's own folder, named for the control
/// plane so two of them are two files.
public enum LocalCopyFile {
    /// The file's name carries the address percent-encoded, which no two addresses share. `support`
    /// is the app's own folder for what it keeps, which each app names for its platform.
    public static func url(for plane: ControlPlane, in support: URL) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-."))
        let name = plane.description.addingPercentEncoding(withAllowedCharacters: allowed) ?? plane.description
        return support.appending(path: "Sail").appending(path: "LocalCopy").appending(path: name + ".sqlite3")
    }

    /// The file, the two that go with it while it is open, and the note that it is damaged, in
    /// the order they are deleted: the journal before the database it belongs to, and the note last.
    static func files(of url: URL) -> [URL] {
        ["-wal", "-shm", "", damagedSuffix].map { URL(filePath: url.path + $0) }
    }

    static let damagedSuffix = ".damaged"

    /// Whether a read found the copy damaged, so that it is deleted at the next open.
    static func isMarked(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path + damagedSuffix)
    }

    static func markDamaged(_ url: URL) {
        FileManager.default.createFile(atPath: url.path + damagedSuffix, contents: nil)
    }

    /// Everything of the copy at `url` is gone from the disk. Sign Out calls this for the plane it
    /// leaves; a copy that is open is closed first (``LocalCopy/deleteFromDisk()``).
    public static func remove(at url: URL) throws {
        for file in files(of: url) where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }
}
