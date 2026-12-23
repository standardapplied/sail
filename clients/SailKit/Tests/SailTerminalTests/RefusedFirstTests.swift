import Foundation
import SailKitTestSupport
@testable import SailTerminal
import SailTerminalWire
import Testing

/// This machine's host refuses an account it does not serve once the two agree on the wire, and
/// hangs up before it reads the `Hello`: a client whose `Hello` then finds the connection closed
/// still reads what the host said. Each test holds the client's `Hello` until the host has
/// answered and closed, so the `Hello` fails every time, as it does against the real host
/// whenever the host is the quicker.
@Suite(.timeLimit(.minutes(1))) struct RefusedFirstTests {
    @Test func aRefusalGivenBeforeTheHelloCouldBeWrittenIsThrownInTheHostsWords() async throws {
        let refusal = HostRefusal(message: "This terminal host serves ada alone, and this connection is grace's.", remedy: [])
        await #expect(throws: TerminalError.refused(refusal)) { try await Self.admitted(by: refusal) }
    }

    @Test func aHostThatLeftBeforeTheHelloSayingNothingIsStillALostConnection() async throws {
        await #expect(throws: TerminalError.unreachable("a write failed: Broken pipe")) { try await Self.admitted(by: nil) }
    }

    /// What a client's admission answers at a host that says `refusal`, or nothing, and closes
    /// before the client's `Hello` is written.
    private static func admitted(by refusal: HostRefusal?) async throws -> Admission {
        let host = try FakeHost()
        let connection = try Connection.connect(to: host.address, timeout: Patience.answer)
        let peer = try await host.accept()
        let hello = await HeldWrites(of: connection)
        let admitted = Task { try await onThread { try connection.admit(token: "") } }
        try await peer.refuse(refusal)
        hello.release()
        return try await admitted.value
    }
}

/// Holds every frame a connection would write from when this is made until ``release()``, as a
/// write in progress on another thread does: the magic, which is no frame, is written meanwhile.
/// It holds them inside a write of one byte of input, which is sent first once released; the tests
/// here release it only after the host has closed, so nothing of it arrives.
private final class HeldWrites: Sendable {
    private let released = DispatchSemaphore(value: 0)

    init(of connection: Connection) async {
        await withCheckedContinuation { holding in
            Thread { [released] in
                _ = try? connection.sendInput([0]) {
                    holding.resume()
                    released.wait()
                    return 0
                }
            }.start()
        }
    }

    func release() {
        released.signal()
    }
}
