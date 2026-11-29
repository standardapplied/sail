#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
@testable import SailAPI
import SailKitTestSupport
import Testing

/// This Mac's disk as the local workspaces read it: a path holding a NUL names nothing; an entry
/// that cannot be looked at is left out of its folder's listing, never a failure of it; a path is
/// resolved inside a folder only while every step stays in it; a whole disk is known as one; a file
/// is read by its descriptor.
@Suite struct LocalDiskTests {
    @Test func aPathHoldingANulNamesNothing() {
        let disk = Scratch()
        let named = Array(disk.path.utf8) + [0, 0x61]
        #expect(LocalDisk.real(named) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(LocalDisk.node(named, following: true) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(LocalDisk.entries(of: named, limit: 1).map(\.entries) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(LocalDisk.real(Array("/a\u{0}".utf8), within: Array(disk.path.utf8)) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(LocalDisk.reading(named) { _ in true } == .failure(LocalDisk.Failure(code: EINVAL)))
    }

    /// Each step from the folder as `realpath` takes it, and none past the folder: a link out of it,
    /// absolute or relative, or a `..` above it, ends the walk there.
    @Test func aPathIsResolvedInsideItsFolderAndNeverPastIt() {
        let disk = Scratch()
        let root = disk.folder("sail"), outside = disk.folder("outside")
        disk.folder("sail/src/lib")
        disk.file("sail/src/lib/a.swift")
        disk.link("sail/up", to: "..")
        disk.link("sail/out", to: outside)
        disk.link("sail/home", to: root)
        disk.link("sail/lib", to: "src/./lib")
        disk.link("sail/inside", to: root + "/src")
        disk.link("sail/around", to: root + "/../outside")
        disk.link("sail/loop", to: "loop")
        func real(_ relative: String) -> Result<String, LocalDisk.Failure>? {
            LocalDisk.real(Array(relative.utf8), within: Array(root.utf8)).map { $0.map { String(decoding: $0, as: UTF8.self) } }
        }
        #expect(real("") == .success(root) && real("/") == .success(root) && real("/./src//lib/") == .success(root + "/src/lib"))
        #expect(real("/src/lib/../lib/a.swift") == .success(root + "/src/lib/a.swift"))
        #expect(real("/lib/a.swift") == .success(root + "/src/lib/a.swift") && real("/inside/lib") == .success(root + "/src/lib"))
        #expect(real("/home") == .success(root) && real("/home/src/..") == .success(root))
        for out in ["/..", "/src/../..", "/up", "/up/sail", "/out", "/out/x", "/around"] {
            #expect(real(out) == nil, "\(out) led out and was walked")
        }
        #expect(real("/none") == .failure(LocalDisk.Failure(code: ENOENT)))
        #expect(real("/src/lib/a.swift/x") == .failure(LocalDisk.Failure(code: ENOTDIR)))
        #expect(real("/loop") == .failure(LocalDisk.Failure(code: ELOOP)))
    }

    @Test func aWholeDiskIsKnownFromAFolderOnIt() {
        let disk = Scratch()
        #expect(LocalDisk.isVolumeRoot(Array("/".utf8)) && LocalDisk.isVolumeRoot(Array("/dev".utf8)))
        #expect(!LocalDisk.isVolumeRoot(Array(disk.folder("plain").utf8)) && !LocalDisk.isVolumeRoot(Array((disk.path + "/gone").utf8)))
    }

    /// A Mac's data volume is a disk of its own; `/Users`, firmlinked onto it from the start-up
    /// disk, is a folder.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Volumes/Data/private")))
    func aMacsDataVolumeIsADiskAndItsFirmlinkedFoldersAreNot() {
        #expect(LocalDisk.isVolumeRoot(Array("/System/Volumes/Data".utf8)) && !LocalDisk.isVolumeRoot(Array("/Users".utf8)))
    }

    @Test func aFileIsReadByItsDescriptor() throws {
        let disk = Scratch()
        let file = disk.file("notes.md", "hello, disk")
        let read = LocalDisk.reading(Array(file.utf8)) { file in (file.node, file.bytes(at: 7, count: 100), file.bytes(at: 0, count: 0)) }
        let (node, bytes, none) = try read.get()
        #expect(node.kind == .file && node.size == 11 && bytes == .success(Array("disk".utf8)) && none == .success([]))
        #expect(LocalDisk.reading(Array(disk.path.utf8)) { $0.bytes(at: 0, count: 1) } == .success(.failure(LocalDisk.Failure(code: EISDIR))))
        disk.link("link.md", to: file)
        #expect(LocalDisk.reading(Array((disk.path + "/link.md").utf8)) { _ in true } == .failure(LocalDisk.Failure(code: ELOOP)), "a link at the end was followed")
        #expect(LocalDisk.reading(Array((disk.path + "/gone").utf8)) { _ in true } == .failure(LocalDisk.Failure(code: ENOENT)))
    }

    @Test func anEntryThatCannotBeLookedAtIsLeftOut() throws {
        let disk = Scratch()
        let shut = disk.folder("shut")
        disk.file("shut/inside")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: shut)
        #expect(LocalDisk.entries(of: Array(shut.utf8), limit: 10).map(\.entries) == .success([]))
        #expect(LocalDisk.entries(of: Array(disk.path.utf8), limit: 10).map { $0.entries.map(\.name) } == .success([Array("shut".utf8)]))
    }
}
