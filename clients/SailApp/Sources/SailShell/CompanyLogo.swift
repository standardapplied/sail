import AppKit
import SailAPI

/// The company's logo the rail's tile shows (DESIGN-SYSTEM.md section 4): read with the person's sign-in once for each image the
/// server names (`me.server.logo`, by its server and `etag`) and held in memory, so a read of the person that names the same image
/// reads nothing. None while the server names none, while it is read and where its read failed: the tile then says the monogram. A
/// read that failed is asked again at the next change of what the window says of the company.
@MainActor
package final class CompanyLogo {
    /// One image the server names.
    private struct Key: Hashable {
        let server: String
        let etag: String
    }

    /// Reads the logo as the person signed in; nil, no one is.
    var send: @MainActor (Endpoint<Data>) async throws(SailError) -> Data = { _ throws(SailError) in throw .signIn(.signedOut) }
    /// The image the tile shows changed: the logo, or nil for the monogram.
    var onChange: @MainActor (NSImage?) -> Void = { _ in }

    /// The image the tile shows now.
    package private(set) var image: NSImage?
    /// The read under way, what a test awaits.
    package private(set) var reading: Task<Void, Never>?
    /// The image the server named last, shown or read.
    private var wanted: Key?
    /// Each image read since launch.
    private var held: [Key: NSImage] = [:]

    package init() {}

    /// The logo `server` names shown: at once where it is held, else read; none where it names none.
    package func show(_ server: Me.Server?) {
        let key = server.flatMap { server in server.logo.map { Key(server: server.id, etag: $0.etag) } }
        guard key != wanted else { return }
        wanted = key
        reading?.cancel()
        reading = nil
        guard let key else { return say(nil) }
        if let image = held[key] { return say(image) }
        say(nil)
        reading = Task { [weak self, send] in
            let bytes: Data?
            do throws(SailError) {
                bytes = try await send(.serverLogo)
            } catch {
                bytes = nil
            }
            guard let self, !Task.isCancelled, wanted == key else { return }
            reading = nil
            guard let image = bytes.flatMap(NSImage.init(data:)) else {
                wanted = nil
                return
            }
            held[key] = image
            say(image)
        }
    }

    private func say(_ image: NSImage?) {
        guard image !== self.image else { return }
        self.image = image
        onChange(image)
    }
}
