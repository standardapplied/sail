import Foundation
import SailAPI
import Testing

/// The user menu says who is signed in, from what the account knows: the name the server gives,
/// else the handle; `@handle · Role`; the control plane signed in to; and offers what can be done. Its Appearance is this Mac's, the Mac's own (System) until a person chooses.
@Suite struct UserMenuContentTests {
    static let uday = Whoami(fde: "uday", displayName: "Uday Chandra", role: .known(.admin), capabilities: [])
    static let server = "sail.example.com"

    @Test func signedInAndConnectedItSaysWhoAndWhereAndOffersAccountChangeServerAndSignOut() {
        let menu = UserMenuContent.signedIn(handle: "uday", whoami: Self.uday, server: Self.server, unreachable: false, refreshing: false)
        #expect(menu.name == "Uday Chandra" && menu.disc == .initial("U") && menu.detail == "@uday · Admin" && menu.plane == .connected)
        #expect(menu.server == Self.server && menu.items == [.account, .changeServer, .signOut])
    }

    @Test func withNoNameFromTheServerTheHandleIsTheName() {
        let ana = Whoami(fde: "ana", role: .known(.member), capabilities: [])
        let menu = UserMenuContent.signedIn(handle: "ana", whoami: ana, server: Self.server, unreachable: false, refreshing: false)
        #expect(menu.name == "ana" && menu.disc == .initial("A") && menu.detail == "@ana · Member")
        let blank = Whoami(fde: "ana", name: "", displayName: "", role: .known(.member), capabilities: [])
        let empty = UserMenuContent.signedIn(handle: "ana", whoami: blank, server: Self.server, unreachable: false, refreshing: false)
        #expect(empty.name == "ana" && empty.disc == .initial("A"), "an empty name from the server is no name: \(empty.name)")
        let unknown = UserMenuContent.signedIn(handle: "ana", whoami: nil, server: Self.server, unreachable: false, refreshing: false)
        #expect(unknown.name == "ana" && unknown.detail == "@ana")
    }

    @Test func theControlPlanesStateIsWhatItLastAnswered() {
        let reach = { (unreachable: Bool, refreshing: Bool) in
            UserMenuContent.signedIn(handle: "uday", whoami: Self.uday, server: Self.server, unreachable: unreachable, refreshing: refreshing).plane
        }
        #expect(reach(false, false) == .connected && reach(false, true) == .connected)
        #expect(reach(true, false) == .unreachable && reach(true, true) == .reconnecting)
    }

    /// Signed out: a person's disc, "Not signed in" alone, and Sign In.
    @Test func signedOutItOffersSignIn() {
        let menu = UserMenuContent.signedOut
        #expect(menu.name == "Not signed in" && menu.disc == .person && menu.detail == nil && menu.plane == nil)
        #expect(menu.items == [.signIn])
    }

    /// While the app asks who it is signed in as (at launch, or brought forward) and knows no one
    /// yet, the menu says it is checking, never "Not signed in": no disc, nothing under it, and
    /// Account, which shows what the pane knows.
    @Test func whileCheckingItSaysSo() {
        let menu = UserMenuContent.checking
        #expect(menu.name == "Checking" && menu.disc == nil && menu.detail == nil && menu.plane == nil)
        #expect(menu.items == [.changeServer, .signOut])
    }

    /// Change Server is offered whether the control plane answers or not, however the person got there.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func whateverTheControlPlaneAnswersItOffersChangeServer(_ unreachable: Bool, _ refreshing: Bool) {
        let menu = UserMenuContent.signedIn(handle: "uday", whoami: Self.uday, server: Self.server, unreachable: unreachable, refreshing: refreshing)
        #expect(menu.items == [.account, .changeServer, .signOut])
    }

    @Test func theItemsThatLeaveAreChangeServerAndSignOut() {
        #expect(UserMenuContent.Item.allCases.map(\.leaves) == [false, true, true, false])
    }

    /// The menu says the handle and the role in one line, the handle alone while the role is not
    /// known; Account alone has a key.
    @Test func theMenuSaysTheHandleAndTheRole() {
        let menu = UserMenuContent.signedIn(handle: "uday", whoami: Self.uday, server: Self.server, unreachable: false, refreshing: false)
        #expect(menu.detail == "@uday · Admin")
        let unknown = UserMenuContent.signedIn(handle: "ana", whoami: nil, server: Self.server, unreachable: false, refreshing: false)
        #expect(unknown.detail == "@ana")
        #expect(UserMenuContent.Item.allCases.map(\.key) == [",", nil, nil, nil])
    }

    /// On the main actor, as ``SignInMemoryTests`` are: Foundation's `UserDefaults` on Linux is not
    /// safe to write from several threads at once.
    @MainActor @Test func appearanceIsAutoUntilChosenAndRemembered() throws {
        let defaults = try #require(UserDefaults(suiteName: "appearance-\(UUID().uuidString)"))
        #expect(Appearance.stored(in: defaults) == .auto)
        Appearance.dark.store(in: defaults)
        #expect(Appearance.stored(in: defaults) == .dark)
        defaults.set("violet", forKey: Appearance.key)
        #expect(Appearance.stored(in: defaults) == .auto, "an unknown value is Auto")
        #expect(Appearance.allCases.map(\.said) == ["Light", "Dark", "System"])
    }
}
