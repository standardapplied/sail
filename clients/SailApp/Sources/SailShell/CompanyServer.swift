import SailAPI
import SailControls
import SailSession

/// The company as the window says it (DESIGN-SYSTEM.md section 4), and every write of it: the server the store holds (`me.server`:
/// its name and logo, as the person's read and every `server.changed` since tell it, whoever changed it), or the server's answer to
/// this person's last write of it (`PATCH /v1/server`, `PUT` and `DELETE /v1/server/logo`) while the store's server is still the one
/// the answer was given over, so the writer sees it before its event comes; `Sail` while it names none. A write's answer for a person
/// no longer signed in here is let go.
@MainActor
package final class CompanyServer {
    /// The person's store; another one lets go of the answer.
    var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            answered = nil
            era += 1
        }
    }

    /// The API as the person signed in; nil, no one is.
    var reach: @MainActor () -> SailClient? = { nil }
    /// What the window says of the company changed by an answer: the window says it again.
    var onChange: @MainActor () -> Void = {}

    /// The server's answer to the last write, and the server as read when it was asked.
    private var answered: (server: Me.Server, over: Me.Server?)?
    /// Which person's store writes are answered for.
    private var era = 0

    package init() {}

    /// The server as the window says it: the last answer while the store's read is the one it was given over, else the read's.
    /// What else of the person the store rewrites (a count, a channel's unread, a stream's event) leaves it.
    package var server: Me.Server? {
        if let answered, answered.over == store?.me?.server { return answered.server }
        return store?.me?.server
    }

    /// The company the server names.
    package var company: Company {
        Company.named(server?.name)
    }

    /// `endpoint` sent as the person signed in, its answer the company from now: refused in the server's words, or as signed out.
    /// An answer that comes once another person's store is held changes nothing.
    package func write(_ endpoint: Endpoint<Me.Server>) async throws(SailError) {
        guard let client = reach() else { throw .signIn(.signedOut) }
        let asked = era, over = store?.me?.server
        let server = try await client.send(endpoint)
        guard asked == era else { return }
        answered = (server, over)
        onChange()
    }
}
