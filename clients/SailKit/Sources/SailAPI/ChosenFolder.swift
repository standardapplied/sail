#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation

/// A folder the person chose for a new terminal of this Mac's (New terminal in folder…), looked at once as it is chosen: its real
/// path, every link and `..` resolved, or why a shell cannot start there, in words a person reads. A shell in `/` is fine. Nothing of
/// it is kept: the terminal that opens there keeps its own folder.
public enum ChosenFolder {
    /// Why a chosen folder makes no terminal.
    public enum Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        /// Nothing there now (gone since it was chosen), by the path as a person reads it.
        case notFound(String)
        /// A file, or anything but a folder, there.
        case notAFolder(String)
        /// This Mac's privacy or the folder's own permission keeps Sail out: the folder macOS asks the person about, else its own.
        case notPermitted(String)
        /// It cannot be opened for another reason the disk gives.
        case notReadable(String)

        public var description: String {
            switch self {
            case let .notFound(path): "No folder at \(path)."
            case let .notAFolder(path): "\(path) is not a folder."
            case let .notPermitted(name): LocalWords.mayNotRead(name)
            case let .notReadable(path): "\(path) cannot be read."
            }
        }
    }

    /// What the disk says of a path: where it resolves, what stands there, and whether a shell can open it and go in.
    package struct Look: Equatable, Sendable {
        package let real: Result<String, LocalDisk.Failure>
        package let kind: Result<LocalDisk.Node.Kind, LocalDisk.Failure>
        package let opens: LocalDisk.Failure?

        package init(real: Result<String, LocalDisk.Failure>, kind: Result<LocalDisk.Node.Kind, LocalDisk.Failure>, opens: LocalDisk.Failure?) {
            self.real = real
            self.kind = kind
            self.opens = opens
        }
    }

    /// Path `path`, chosen on this Mac whose home is `home`, looked at on the disk: its real path, or why no terminal opens there.
    /// It reads the disk, so it is asked off the main thread.
    public static func check(_ path: String, home: String) -> Result<String, Refusal> {
        check(path, look(path), home: home)
    }

    /// Path `path` as the disk says it is now: resolved, then what stands at the real path, then whether it opens as a folder to
    /// be read and may be gone into (a shell's `cd`).
    package static func look(_ path: String) -> Look {
        let real = LocalDisk.real(Array(path.utf8)).map { String(decoding: $0, as: UTF8.self) }
        guard case let .success(resolved) = real else { return Look(real: real, kind: .failure(LocalDisk.Failure(code: ENOENT)), opens: nil) }
        let bytes = Array(resolved.utf8)
        let kind = LocalDisk.node(bytes, following: true).map(\.kind)
        guard case .success(.folder) = kind else { return Look(real: real, kind: kind, opens: nil) }
        let opens: LocalDisk.Failure? = switch LocalDisk.Place.folder(bytes) {
        case let .failure(failure): failure
        case .success: access(resolved, X_OK) == 0 ? nil : LocalDisk.Failure(code: errno)
        }
        return Look(real: real, kind: kind, opens: opens)
    }

    /// What `look`, a look at path `path`, says: the folder's real path, or why no terminal opens there, said by the path the person
    /// chose (`~/…` under `home`), or by the folder macOS asks about where its privacy keeps Sail out.
    package static func check(_ path: String, _ look: Look, home: String) -> Result<String, Refusal> {
        let shown = LocalPlaces.shown(path, home: home)
        func refused(_ failure: LocalDisk.Failure) -> Refusal {
            failure.notPermitted ? .notPermitted(LocalPlaces.asked(about: path, home: home)) : failure.notFound ? .notFound(shown) : .notReadable(shown)
        }
        switch (look.real, look.kind, look.opens) {
        case let (.failure(failure), _, _), let (_, .failure(failure), _):
            return .failure(refused(failure))
        case (_, .success(let kind), _) where kind != .folder:
            return .failure(.notAFolder(shown))
        case let (_, _, failure?):
            return .failure(refused(failure))
        case let (.success(real), _, nil):
            return .success(real)
        }
    }
}
#endif
