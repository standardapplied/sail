import Foundation
import SailAPI
import Testing

/// The company the rail's tile and Home's side panel say: the name the server gives it and a monogram of its first two words, or
/// Sail while it gives none; and the write that names it.
@Suite struct CompanyTests {
    @Test(arguments: [
        ("Standard Applied", "SA"), ("Stead", "ST"), ("harbor works ltd", "HW"), ("  Acme  ", "AC"), ("Ünïon Labs", "ÜL"),
        ("R&D Group", "RG"), ("7 Seas", "7S"), ("Ω", "Ω"), ("— Δelta", "ΔE"),
    ])
    func theMonogramIsTheFirstLettersOfTheNamesFirstTwoWords(_ name: String, _ monogram: String) {
        let company = Company.named(name)
        #expect(company == Company(name: name.trimmingCharacters(in: .whitespaces), monogram: monogram, named: true))
    }

    @Test(arguments: [nil, "", "   "] as [String?])
    func aCompanyTheServerNamesNoneOfIsSail(_ name: String?) {
        #expect(Company.named(name) == Company(name: "Sail", monogram: "S", named: false) && Company.named(name) == .unnamed)
    }

    /// `PATCH /v1/server` with the name, or null to clear it, answered by the server as it now stands.
    @Test func namingTheCompanyPatchesTheServer() throws {
        let named = try Endpoint.nameServer("Harbor Works").request
        #expect(named.method == .patch && named.path == "/v1/server" && named.body == Data(#"{"name":"Harbor Works"}"#.utf8))
        #expect(try Endpoint.nameServer(nil).request.body == Data(#"{"name":null}"#.utf8))
        let answer = HTTPResponse(status: 200, body: Data(#"{"id":"srv","name":"Harbor Works","schema_version":1}"#.utf8))
        #expect(try Endpoint.nameServer("Harbor Works").decode(answer) == Me.Server(id: "srv", name: "Harbor Works"))
    }

    /// `me.server.logo` (WIRE.md, `GET /v1/me`) says where the logo is read and which image it is; absent while none is set.
    @Test func theServerSaysItsLogo() throws {
        let set = Data(#"{"id":"srv","name":"Harbor Works","logo":{"url":"/v1/server/logo","etag":"3f2a"}}"#.utf8)
        let server = try JSONDecoder().decode(Me.Server.self, from: set)
        #expect(server == Me.Server(id: "srv", name: "Harbor Works", logo: Me.Server.Logo(url: "/v1/server/logo", etag: "3f2a")))
        #expect(try JSONDecoder().decode(Me.Server.self, from: Data(#"{"id":"srv"}"#.utf8)).logo == nil)
    }

    /// `PUT /v1/server/logo` sends the PNG's bytes as an image, and `DELETE` clears it; each is answered by the server as it now
    /// stands (hand-built from WIRE.md 4n: no recorded example of either exists).
    @Test func theLogoIsSetAsItsBytesAndCleared() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let set = Endpoint.setServerLogo(png).request
        #expect(set.method == .put && set.path == "/v1/server/logo" && set.body == png && set.headers == ["Content-Type": "image/png"])
        let answered = HTTPResponse(status: 200, body: Data(#"{"id":"srv","logo":{"url":"/v1/server/logo","etag":"9c1d"},"schema_version":1}"#.utf8))
        #expect(try Endpoint.setServerLogo(png).decode(answered) == Me.Server(id: "srv", logo: Me.Server.Logo(url: "/v1/server/logo", etag: "9c1d")))
        let removed = Endpoint<Me.Server>.removeServerLogo.request
        #expect(removed.method == .delete && removed.path == "/v1/server/logo" && removed.body == nil)
        let cleared = HTTPResponse(status: 200, body: Data(#"{"id":"srv","name":"Harbor Works","schema_version":1}"#.utf8))
        #expect(try Endpoint<Me.Server>.removeServerLogo.decode(cleared) == Me.Server(id: "srv", name: "Harbor Works"))
        let refused = HTTPResponse(status: 413, body: Data(#"{"error":{"code":"payload_too_large","message":"A logo is at most 256 KiB."}}"#.utf8))
        #expect(throws: SailError.self) { try Endpoint.setServerLogo(png).decode(refused) }
    }

    /// `GET /v1/server/logo` answers the PNG's bytes whole, and a logo that is not set is the server's refusal.
    @Test func theLogoIsReadAsItsBytes() throws {
        let endpoint = Endpoint<Data>.serverLogo
        #expect(endpoint.request.method == .get && endpoint.request.path == "/v1/server/logo" && endpoint.request.body == nil)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(try endpoint.decode(HTTPResponse(status: 200, headers: ["content-type": "image/png"], body: png)) == png)
        let missing = HTTPResponse(status: 404, body: Data(#"{"error":{"code":"not_found","message":"No logo is set."}}"#.utf8))
        #expect(throws: SailError.self) { try endpoint.decode(missing) }
    }
}
