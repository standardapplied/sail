import AppKit
import Foundation
import SailAPI
@testable import SailShell
import Testing

/// The company's logo on the rail's tile, read from its model with no window: read once for each image the server names and held,
/// none while it names none or while it is read, a read that failed asked again at the next change, and a late answer for an image
/// no longer named shown nowhere.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CompanyLogoTests {
    static func server(_ etag: String?, id: String = "00000000000000000000000000000001") -> Me.Server {
        Me.Server(id: id, name: "Harbor Works", logo: etag.map { Me.Server.Logo(url: "/v1/server/logo", etag: $0) })
    }

    /// A square PNG of `side` pixels.
    static func png(side: Int = 32) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// A logo with its sends counted and each answered as `answer` says.
    static func logo(_ answer: @escaping () throws(SailError) -> Data) -> (CompanyLogo, () -> [String], () -> [NSImage?]) {
        let logo = CompanyLogo()
        var sent: [String] = [], told: [NSImage?] = []
        logo.send = { endpoint throws(SailError) in
            sent.append(endpoint.request.route)
            return try answer()
        }
        logo.onChange = { told.append($0) }
        return (logo, { sent }, { told })
    }

    @Test func theLogoIsReadOnceForEachImageAndHeld() async throws {
        let png = try Self.png()
        let (logo, sent, told) = Self.logo { png }
        logo.show(Self.server("a"))
        #expect(logo.image == nil, "the monogram while it is read")
        await logo.reading?.value
        let first = try #require(logo.image)
        #expect(sent() == ["GET /v1/server/logo"] && told().count == 1)
        logo.show(Self.server("a"))
        #expect(sent().count == 1 && logo.image === first, "a read of the person naming the same image reads nothing")
        logo.show(Self.server(nil))
        #expect(logo.image == nil && told().last == .some(nil), "no logo set: the monogram")
        logo.show(Self.server("a"))
        #expect(sent().count == 1 && logo.image === first, "an image read since launch is shown at once")
        logo.show(Self.server("b"))
        #expect(logo.image == nil)
        await logo.reading?.value
        #expect(sent().count == 2 && logo.image != nil && logo.image !== first, "a new etag is a new image")
    }

    @Test func noOneSignedInShowsNoLogoAndReadsNothing() {
        let (logo, sent, _) = Self.logo { () throws(SailError) in throw .signIn(.signedOut) }
        logo.show(nil)
        #expect(logo.image == nil && logo.reading == nil && sent().isEmpty)
    }

    /// A read refused, or of bytes that are no image, leaves the monogram; the next change asks again.
    @Test func aReadThatFailedIsAskedAgain() async throws {
        let png = try Self.png()
        var answers: [Result<Data, SailError>] = [.failure(.unreachable("offline")), .success(Data("not an image".utf8)), .success(png)]
        let (logo, sent, told) = Self.logo { () throws(SailError) in try answers.removeFirst().get() }
        for _ in 0 ..< 2 {
            logo.show(Self.server("a"))
            await logo.reading?.value
            #expect(logo.image == nil && told().isEmpty)
        }
        logo.show(Self.server("a"))
        await logo.reading?.value
        #expect(sent().count == 3 && logo.image != nil)
    }

    /// The image named changed while the read of the one before was out: its answer is shown nowhere.
    @Test func aLateAnswerForAnotherImageIsLetGo() async throws {
        let png = try Self.png()
        let held = AsyncStream<Void>.makeStream()
        let logo = CompanyLogo()
        var sends = 0
        logo.send = { _ throws(SailError) in
            sends += 1
            if sends == 1 { for await _ in held.stream {} }
            return png
        }
        logo.show(Self.server("a"))
        let late = try #require(logo.reading)
        logo.show(Self.server(nil, id: "00000000000000000000000000000002"))
        held.continuation.finish()
        await late.value
        #expect(logo.image == nil && sends == 1)
    }
}
