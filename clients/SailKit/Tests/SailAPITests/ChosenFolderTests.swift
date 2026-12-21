#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
@testable import SailAPI
import SailKitTestSupport
import Testing

/// A folder chosen for a new terminal of this Mac's, looked at on the disk: a folder opens at its real path, through a link or a
/// `..`; a file, a path gone, a folder its permissions close and a folder that may be read but not gone into each make none, saying
/// why by the path the person chose, the home said as `~`; this Mac's privacy is said by the folder macOS asks about.
@Suite struct ChosenFolderTests {
    @Test func aFolderOpensAtItsRealPathThroughALinkOrADotDot() throws {
        let disk = Scratch()
        let folder = disk.folder("work/app")
        let link = disk.link("app-link", to: folder)
        #expect(ChosenFolder.check(folder, home: "/nowhere") == .success(folder))
        #expect(ChosenFolder.check(link, home: "/nowhere") == .success(folder))
        #expect(ChosenFolder.check(disk.path + "/work/app/../app", home: "/nowhere") == .success(folder))
        #expect(ChosenFolder.check("/", home: "/nowhere") == .success("/"), "a shell in / was refused")
    }

    @Test func aFileIsNotAFolder() throws {
        let disk = Scratch()
        let file = disk.file("notes.txt", "kept")
        #expect(ChosenFolder.check(file, home: disk.path) == .failure(.notAFolder("~/notes.txt")))
        #expect(ChosenFolder.Refusal.notAFolder("~/notes.txt").description == "~/notes.txt is not a folder.")
        let link = disk.link("to-notes", to: file)
        #expect(ChosenFolder.check(link, home: disk.path) == .failure(.notAFolder("~/to-notes")), "a link to a file was taken")
    }

    @Test func aFolderGoneSinceItWasChosenIsSaid() throws {
        let disk = Scratch()
        let gone = disk.folder("gone")
        try FileManager.default.removeItem(atPath: gone)
        #expect(ChosenFolder.check(gone, home: disk.path) == .failure(.notFound("~/gone")))
        #expect(ChosenFolder.Refusal.notFound("~/gone").description == "No folder at ~/gone.")
        let dangling = disk.link("dangling", to: gone)
        #expect(ChosenFolder.check(dangling, home: disk.path) == .failure(.notFound("~/dangling")))
        #expect(ChosenFolder.check("/elsewhere/gone", home: disk.path) == .failure(.notFound("/elsewhere/gone")), "a path outside the home was said as ~")
    }

    /// A folder that may not be read, or read but not gone into (no search permission, where a shell's `cd` fails), makes none and
    /// says Sail may not read it.
    @Test func aFolderItsPermissionsCloseIsSaid() throws {
        try #require(geteuid() != 0, "root reads every folder")
        let disk = Scratch()
        let closed = disk.folder("closed"), unentered = disk.folder("unentered")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unentered)
        #expect(ChosenFolder.check(closed, home: disk.path) == .failure(.notPermitted("closed")))
        #expect(ChosenFolder.check(unentered, home: disk.path) == .failure(.notPermitted("unentered")))
        #expect(ChosenFolder.Refusal.notPermitted("closed").description == "Sail may not read closed.")
    }

    /// This Mac's privacy keeping Sail out of a folder of the home's Documents is said by Documents, the folder macOS asks the
    /// person about; any other refusal of the disk's says the path cannot be read.
    @Test func whatTheDiskSaysIsSaidByTheFolderAPersonKnows() {
        let home = "/Users/uday", path = home + "/Documents/app"
        let privacy = ChosenFolder.Look(real: .success(path), kind: .success(.folder), opens: LocalDisk.Failure(code: EPERM))
        #expect(ChosenFolder.check(path, privacy, home: home) == .failure(.notPermitted("Documents")))
        let unresolved = ChosenFolder.Look(real: .failure(LocalDisk.Failure(code: EACCES)), kind: .failure(LocalDisk.Failure(code: ENOENT)), opens: nil)
        #expect(ChosenFolder.check(path, unresolved, home: home) == .failure(.notPermitted("Documents")))
        let broken = ChosenFolder.Look(real: .success(path), kind: .success(.folder), opens: LocalDisk.Failure(code: EIO))
        #expect(ChosenFolder.check(path, broken, home: home) == .failure(.notReadable("~/Documents/app")))
        #expect(ChosenFolder.Refusal.notReadable("~/Documents/app").description == "~/Documents/app cannot be read.")
        let device = ChosenFolder.Look(real: .success("/dev/null"), kind: .success(.other), opens: nil)
        #expect(ChosenFolder.check("/dev/null", device, home: home) == .failure(.notAFolder("/dev/null")))
    }
}
#endif
