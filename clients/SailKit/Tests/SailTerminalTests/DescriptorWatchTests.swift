#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
@testable import SailTerminal
import Synchronization
import Testing

/// The tripwire of every close the kit makes: it names a close of a number the closer no longer
/// owns, and leaves the number alone, since it may be another's now.
@Suite(.timeLimit(.minutes(1))) struct DescriptorWatchTests {
    @Test func aDescriptorTheWatchSawMadeIsClosedWithNoWordSaid() throws {
        let watch = DescriptorWatch()
        let pipe = try Self.ends()
        watch.opened(pipe.read, as: "the reader")
        #expect(watch.closing(pipe.read, as: "the reader"))
        close(pipe.read)
        close(pipe.write)
        #expect(watch.reports.isEmpty)
    }

    @Test func aSecondCloseNamesTheFirstCloser() throws {
        let watch = DescriptorWatch()
        let pipe = try Self.ends()
        watch.opened(pipe.read, as: "the reader")
        #expect(watch.closing(pipe.read, as: "the first closer"))
        #expect(!watch.closing(pipe.read, as: "the second closer"))
        let said = try #require(watch.reports.first)
        #expect(said.contains("closed by the second closer after the first closer closed it"))
        close(pipe.read)
        close(pipe.write)
    }

    #if canImport(Darwin)
    /// Read on Darwin alone: glibc names a frame only by a symbol its binary exports, and a test's
    /// own function is not one.
    @Test func bothClosersStacksAreNamedThoughOnlyTheirAddressesWereTaken() throws {
        let watch = DescriptorWatch()
        let pipe = try Self.ends()
        watch.opened(pipe.read, as: "the reader")
        #expect(firstClose(of: pipe.read, by: watch))
        #expect(!watch.closing(pipe.read, as: "the second closer"))
        let said = try #require(watch.reports.first)
        #expect(said.contains("firstClose"), "the first closer's stack does not name the function that closed")
        #expect(said.components(separatedBy: "bothClosersStacksAreNamedThoughOnlyTheirAddressesWereTaken").count > 2, "one of the two stacks does not name this test")
        close(pipe.read)
        close(pipe.write)
    }

    private func firstClose(of descriptor: Int32, by watch: DescriptorWatch) -> Bool {
        watch.closing(descriptor, as: "the first closer")
    }
    #endif

    @Test func aNumberTheKitNeverMadeIsNotClosed() throws {
        let watch = DescriptorWatch()
        let pipe = try Self.ends()
        #expect(!watch.closing(pipe.read, as: "a stranger"))
        #expect(try #require(watch.reports.first).contains("closed by a stranger and the kit never made it"))
        close(pipe.read)
        close(pipe.write)
    }

    @Test func aNumberAnotherThingTookAfterItsCloseIsLeftOpenAndBothOwnersNamed() throws {
        let watch = DescriptorWatch()
        let mine = try Self.ends(), other = try Self.ends()
        let made = try #require(DescriptorWatch.fstatLook(mine.read)), taken = try #require(DescriptorWatch.fstatLook(other.read))
        watch.opened(mine.read, as: "the connection")
        try #require(dup2(other.read, mine.read) == mine.read)
        #expect(!watch.closing(mine.read, as: "the stale closer"))
        let said = try #require(watch.reports.first)
        #expect(said.contains("was made as the connection, then \(made), at"))
        #expect(said.contains("and is now \(taken), so"))
        #expect(said.contains("so the stale closer did not close it"))
        var status = stat()
        #expect(fstat(mine.read, &status) == 0, "the number another thing holds was closed")
        [mine.read, mine.write, other.read, other.write].forEach { close($0) }
    }

    /// What a macOS that has just started says of the first unix socket it is asked about: number
    /// 0, and another number from the second asking on. A watch that took the first answer said the
    /// first listener a fresh virtual machine's test run made was another's when it was closed.
    @Test func aSocketTheKernelNumbersAtItsSecondAskingIsStillItself() {
        let askings = Mutex(0)
        let watch = DescriptorWatch(look: { _ in
            let asking = askings.withLock { asked in
                asked += 1
                return asked
            }
            return DescriptorWatch.Identity(device: -1, node: asking == 1 ? 0 : 3, kind: UInt32(S_IFSOCK))
        })
        watch.opened(7, as: "the listener")
        #expect(watch.closing(7, as: "the listener"))
        #expect(watch.reports.isEmpty)
    }

    private static func ends() throws -> (read: Int32, write: Int32) {
        var made: [Int32] = [-1, -1]
        try #require(pipe(&made) == 0)
        return (made[0], made[1])
    }
}
