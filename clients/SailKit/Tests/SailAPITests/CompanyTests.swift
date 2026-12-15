import SailAPI
import Testing

/// The company the Company Rail's tile and the side panel's title say, from the control plane signed in to while the server names
/// none: its host as the person knows it, and a monogram of its first two words.
@Suite struct CompanyTests {
    @Test(arguments: [
        ("sail.standard-applied.com", "SA"), ("standardapplied.com", "ST"), ("www.harbor.dev", "HA"), ("app.stead.io", "ST"),
        ("acme_labs.example.org", "AL"), ("localhost:7979", "LO"), ("127.0.0.1:7979", "12"), ("[::1]:7979", "1"), ("sail.com", "SA"),
        ("ops.sail.example.com", "OS"),
    ])
    func theMonogramIsTheFirstLettersOfTheHostsFirstTwoWords(_ named: String, _ monogram: String) {
        #expect(Company.of(named: named) == Company(name: named, monogram: monogram))
    }

    @Test func aControlPlaneIsTheCompanyOfItsNamedHost() throws {
        let plane = try ControlPlane(address: "https://Sail.Standard-Applied.com:8443/")
        #expect(Company.of(plane) == Company(name: "sail.standard-applied.com:8443", monogram: "SA"))
    }
}
