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

/// This Mac's disk as the local workspaces read it: a path holding a NUL names nothing; a place
/// inside a folder is walked to through the folders held open, only while every step stays in the
/// folder, and a folder swapped for a link after the walk passed it leads nowhere new; an entry
/// that cannot be looked at is left out of its folder's listing; a file is read by its descriptor.
@Suite struct LocalDiskTests {
    static func folder(_ path: String) throws -> LocalDisk.Place {
        try LocalDisk.Place.folder(Array(path.utf8)).get()
    }

    static func node(_ path: String) -> LocalDisk.Node? {
        try? LocalDisk.node(Array(path.utf8), following: false).get()
    }

    @Test func aPathHoldingANulNamesNothing() throws {
        let disk = Scratch()
        let named = Array(disk.path.utf8) + [0, 0x61]
        #expect(LocalDisk.real(named) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(LocalDisk.node(named, following: true) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(LocalDisk.Place.folder(named).map(\.node) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(try Self.folder(disk.path).walked(Array("/a\u{0}".utf8))?.map(\.node) == .failure(LocalDisk.Failure(code: EINVAL)))
    }

    /// Each step from the folder as `realpath` takes it, and none past the folder: a link out of it,
    /// absolute or relative, or a `..` above it, ends the walk there.
    @Test func aPathIsWalkedInsideItsFolderAndNeverPastIt() throws {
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
        let folder = try Self.folder(root)
        func at(_ relative: String) -> Result<LocalDisk.Node, LocalDisk.Failure>? {
            folder.walked(Array(relative.utf8))?.map(\.node)
        }
        func there(_ path: String) -> Result<LocalDisk.Node, LocalDisk.Failure>? {
            Self.node(path).map { .success($0) }
        }
        #expect(at("") == there(root) && at("/") == there(root) && at("/./src//lib/") == there(root + "/src/lib"))
        #expect(at("/src/lib/../lib/a.swift") == there(root + "/src/lib/a.swift"))
        #expect(at("/lib/a.swift") == there(root + "/src/lib/a.swift") && at("/inside/lib") == there(root + "/src/lib"))
        #expect(at("/home") == there(root) && at("/home/src/..") == there(root))
        #expect(folder.walked(Array("/lib".utf8), following: false)?.map(\.node) == there(root + "/lib"), "a link at the end was followed")
        for out in ["/..", "/src/../..", "/up", "/up/sail", "/out", "/out/x", "/around"] {
            #expect(at(out) == nil, "\(out) led out and was walked")
        }
        #expect(at("/none") == .failure(LocalDisk.Failure(code: ENOENT)))
        #expect(at("/src/lib/a.swift/x") == .failure(LocalDisk.Failure(code: ENOTDIR)))
        #expect(at("/loop") == .failure(LocalDisk.Failure(code: ELOOP)))
        #expect(folder.leads(Array("out".utf8)) == .outside && folder.leads(Array("loop".utf8)) == .refused(LocalDisk.Failure(code: ELOOP)))
        #expect(folder.leads(Array("lib".utf8)) == Self.node(root + "/src/lib").map { .to($0) })
    }

    /// A folder on the way swapped for a link to outside once the walk passed it: what is listed,
    /// read, looked at and walked on to is reached from the folders held open, and so is inside; a
    /// name that is now a link where the walk ended is refused, never followed.
    @Test func aFolderSwappedForALinkAfterTheWalkPassedItLeadsNowhereOutside() throws {
        let disk = Scratch()
        let root = disk.folder("sail"), outside = disk.folder("outside")
        disk.file("sail/a/sub/f", "inside")
        disk.file("outside/sub/f", "OUTSIDE")
        disk.file("outside/sub/SECRET")
        let folder = try Self.folder(root)
        let sub = try #require(folder.walked(Array("/a/sub".utf8))).get()
        let file = try #require(folder.walked(Array("/a/sub/f".utf8))).get()
        let a = try #require(folder.walked(Array("/a/.".utf8))).get()
        try FileManager.default.moveItem(atPath: root + "/a", toPath: root + "/a-was")
        disk.link("sail/a", to: outside)
        #expect(try sub.entries(limit: 10).get().entries.map(\.name) == [Array("f".utf8)], "a listing went outside")
        #expect(file.reading { $0.bytes(at: 0, count: 100) } == .success(.success(Array("inside".utf8))), "a read went outside")
        #expect(try #require(a.walked(Array("sub/f".utf8))).get().node == Self.node(root + "/a-was/sub/f"), "a walk on went outside")
        #expect(file.node == Self.node(root + "/a-was/sub/f"))
        try FileManager.default.moveItem(atPath: root + "/a-was/sub", toPath: root + "/a-was/sub-was")
        disk.link("sail/a-was/sub", to: outside + "/sub")
        #expect((try? sub.entries(limit: 10).get()) == nil, "a folder swapped for a link was followed")
        #expect(sub.walked(Array("f".utf8)) == nil, "a walk on from a folder swapped for a link went outside")
        try FileManager.default.moveItem(atPath: root + "/a-was/sub-was/f", toPath: root + "/a-was/sub-was/f-was")
        disk.link("sail/a-was/sub-was/f", to: outside + "/sub/f")
        #expect(file.reading { _ in true } == .failure(LocalDisk.Failure(code: ELOOP)), "a file swapped for a link was followed")
    }

    @Test func aFileIsReadByItsDescriptor() throws {
        let disk = Scratch()
        disk.file("notes.md", "hello, disk")
        disk.link("link.md", to: "notes.md")
        let folder = try Self.folder(disk.path)
        let read = try #require(folder.walked(Array("/notes.md".utf8))).get().reading { file in (file.node, file.bytes(at: 7, count: 100), file.bytes(at: 0, count: 0)) }
        let (node, bytes, none) = try read.get()
        #expect(node.kind == .file && node.size == 11 && bytes == .success(Array("disk".utf8)) && none == .success([]))
        #expect(folder.reading { $0.bytes(at: 0, count: 1) } == .success(.failure(LocalDisk.Failure(code: EISDIR))))
        let link = try #require(folder.walked(Array("/link.md".utf8), following: false)).get()
        #expect(link.reading { _ in true } == .failure(LocalDisk.Failure(code: ELOOP)), "a link at the end was followed")
    }

    @Test func anEntryThatCannotBeLookedAtIsLeftOut() throws {
        let disk = Scratch()
        let shut = disk.folder("shut")
        disk.file("shut/inside")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: shut)
        let folder = try Self.folder(disk.path)
        #expect(try #require(folder.walked(Array("/shut".utf8))).get().entries(limit: 10).map(\.entries) == .success([]))
        #expect(folder.entries(limit: 10).map { $0.entries.map(\.name) } == .success([Array("shut".utf8)]))
        #expect(folder.entries(limit: 0).map(\.truncated) == .success(true))
    }

    /// Settings can change only this Mac's privacy (`EPERM`), never a folder's own permissions.
    @Test func onlyThisMacsPrivacyIsAPrivacyRefusal() {
        #expect(LocalDisk.Failure(code: EPERM).privacy && LocalDisk.Failure(code: EPERM).notPermitted)
        #expect(!LocalDisk.Failure(code: EACCES).privacy && LocalDisk.Failure(code: EACCES).notPermitted)
    }
}
#endif
