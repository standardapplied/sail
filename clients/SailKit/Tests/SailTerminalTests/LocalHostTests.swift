#if LOCAL_HOST
import Foundation
@testable import SailTerminal
import Testing

/// Where this machine's own terminal host listens, and who listens there.
@Suite struct LocalHostTests {
    /// The process listening at a unix socket is told by its pid: here, this test's own; none for a
    /// socket nobody listens at, or for TCP.
    @Test func theListenersPidIsTheProcessThatListens() throws {
        let host = try FakeHost()
        #expect(host.address.listenerPID() == getpid())
        #expect(HostAddress.unix(path: "/tmp/sail-none-\(getpid()).sock").listenerPID() == nil)
        #expect(HostAddress.tcp(host: "127.0.0.1", port: 1).listenerPID() == nil)
    }

    @Test func theLocalHostListensUnderTheAccountsHome() throws {
        #expect(try HostAddress.local(home: "/Users/ada") == .unix(path: "/Users/ada/.sail/local/pty.sock"))
        #expect(try HostAddress.local(home: "/home/ada/") == .unix(path: "/home/ada/.sail/local/pty.sock"))
        guard case let .unix(path) = try HostAddress.local() else {
            Issue.record("the local host is not a unix socket")
            return
        }
        #expect(path.hasSuffix("/.sail/local/pty.sock"))
    }

    @Test func aHomeTooLongForASocketPathIsRefusedNamingTheLimit() {
        let home = "/" + String(repeating: "h", count: 90)
        #expect(throws: TerminalError.badAddress(
            "this machine's terminal host would listen at \(home)/.sail/local/pty.sock, 112 bytes, over the 102 a socket path may take"
        )) { try HostAddress.local(home: home) }
    }
}
#endif
