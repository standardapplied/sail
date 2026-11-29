#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
@testable import SailAPI
import SailKitTestSupport
import Testing

/// This Mac's disk as the local workspaces read it: a path holding a NUL names nothing, and an
/// entry that cannot be looked at is left out of its folder's listing, never a failure of it.
@Suite struct LocalDiskTests {
    @Test func aPathHoldingANulNamesNothing() {
        let disk = Scratch()
        let named = Array(disk.path.utf8) + [0, 0x61]
        #expect(LocalDisk.real(named) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(LocalDisk.node(named, following: true) == .failure(LocalDisk.Failure(code: EINVAL)))
        #expect(LocalDisk.entries(of: named, limit: 1).map(\.entries) == .failure(LocalDisk.Failure(code: EINVAL)))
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
