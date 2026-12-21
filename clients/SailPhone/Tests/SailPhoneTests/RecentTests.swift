import Foundation
@testable import SailPhoneShell
import Testing

struct RecentTests {
    @Test func aRecentIsAPlaceByItsKindAndId() {
        #expect(Recent(kind: .thread, place: "a", title: "", subtitle: "").destination == .thread("a"))
        #expect(Recent(kind: .terminal, place: "a", title: "", subtitle: "").destination == .terminal("a"))
    }

    @Test func theDefaultsHoldWhatWasWrittenAndNothingTheyCannotRead() {
        let name = "phone.recents.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var recents = Recents()
        recents.remember(Recent(kind: .thread, place: "a", title: "A", subtitle: "# sail"))
        recents.write(scope: "s.p", to: defaults)
        #expect(Recents.read(scope: "s.p", from: defaults) == recents)
        #expect(Recents.read(scope: "s.q", from: defaults).items.isEmpty)
        defaults.set(Data("not json".utf8), forKey: Recents.key(scope: "s.bad"))
        #expect(Recents.read(scope: "s.bad", from: defaults).items.isEmpty)
    }

    @Test func moreThanTheCapReadBackKeepsTheNewest() {
        let many = (1...12).map { Recent(kind: .thread, place: "\($0)", title: "", subtitle: "") }
        #expect(Recents(many).items.map(\.place) == (1...8).map(String.init))
    }
}
