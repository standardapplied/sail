import Foundation
import SailAPI
import Testing

/// On the main actor, as the app keeps its defaults: on Linux, Foundation's `UserDefaults` finds a
/// suite by the user name `getpwuid` gives, which another thread's lookup can overwrite, and a
/// write made then lands where no read looks.
@MainActor @Suite struct OpenProjectsTests {
    static func person(_ handle: String, at plane: String = "https://sail.harbor.dev") -> WorkspacesModel.Person {
        WorkspacesModel.Person(handle: handle, admin: false, confirmed: true, controlPlane: plane)
    }

    @Test func theProjectsAPersonLeftOpenAreTheirsAtTheNextLaunch() throws {
        let name = "sail-open-\(UUID().uuidString)"
        let open = OpenProjects(try #require(UserDefaults(suiteName: name)))
        #expect(open.last(of: Self.person("uday")).isEmpty)
        open.keep(["harbor", "lighthouse"], of: Self.person("uday"))
        #expect(OpenProjects(try #require(UserDefaults(suiteName: name))).last(of: Self.person("uday")) == ["harbor", "lighthouse"])
        open.keep([], of: Self.person("uday"))
        #expect(open.last(of: Self.person("uday")).isEmpty)
    }

    @Test func anotherPersonAndAnotherControlPlaneKeepTheirOwn() throws {
        let open = OpenProjects(try #require(UserDefaults(suiteName: "sail-open-\(UUID().uuidString)")))
        open.keep(["harbor"], of: Self.person("uday"))
        #expect(open.last(of: Self.person("mira")).isEmpty)
        #expect(open.last(of: Self.person("uday", at: "https://sail.pier.dev")).isEmpty)
        #expect(Self.person("uday").key(OpenProjects.kind) == "sail.expanded\u{1F}https://sail.harbor.dev\u{1F}uday")
    }
}
