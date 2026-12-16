@testable import SailAPI
import Testing

/// Where on this Mac a folder is, as a person reads it and as macOS guards it.
@Suite struct LocalPlacesTests {
    let home = "/Users/ada"

    @Test func aPathUnderTheHomeIsSaidFromIt() {
        #expect(LocalPlaces.shown(home + "/sail/app", home: home) == "~/sail/app")
        #expect(LocalPlaces.shown(home, home: home) == home && LocalPlaces.shown("/tmp/x", home: home) == "/tmp/x")
        #expect(LocalPlaces.shown("/Users/adam/x", home: home) == "/Users/adam/x")
    }

    /// The folder macOS asks about is the home's guarded one holding the path, by name, else the path's own.
    @Test func theFolderAskedAboutIsTheGuardedOneHoldingIt() {
        #expect(LocalPlaces.asked(about: home + "/Documents/papers", home: home) == "Documents")
        #expect(LocalPlaces.asked(about: home + "/Downloads", home: home) == "Downloads")
        #expect(LocalPlaces.asked(about: home + "/Music/papers", home: home) == "papers")
        #expect(LocalPlaces.guardedFolders(home: home) == ["Desktop", "Documents", "Downloads", "Library"].map { home + "/" + $0 })
    }
}
