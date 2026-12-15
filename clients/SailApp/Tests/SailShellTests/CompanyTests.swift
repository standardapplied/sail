import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import Testing

/// The company and the rail's facts as who is signed in and the server move them, read from the shell's model in a shell never
/// shown: the company named by the server and never by a host, `Sail` while it names none; Name this company offered to an admin
/// alone; the destinations offered and the Inbox's count; the Theme of the account's menu; and the naming sent and refused.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CompanyTests {
    /// Uday signed in, an admin.
    static let admin = SignedIn(
        controlPlane: AccountFlowTests.plane, fde: "uday", until: Date(timeIntervalSinceNow: 3600),
        whoami: .success(Whoami(fde: "uday", name: "uday", displayName: "Uday", role: .known(.admin), capabilities: [.known(.read), .known(.write), .known(.admin)]))
    )

    /// A shell signed in as `who`, the person read with the server named `name`, `inbox` open.
    static func read(as who: SignedIn, server name: String?, inbox: Int = 0) async throws -> ShellApp {
        try await reading(as: who, server: name, inbox: inbox).shell
    }

    /// ``read(as:server:inbox:)``, and the desk the store asks.
    static func reading(as who: SignedIn, server name: String?, inbox: Int = 0) async throws -> (shell: ShellApp, desk: StreamDesk) {
        let (shell, desk, _) = try ChannelsViewTests.shell()
        shell.flow.show(who)
        let me = try #require(await desk.asked.next())
        try #require(me.line == "GET /v1/me")
        me.answer(try Wire.answer("me", seq: 0) { me in
            var server: [String: Any] = ["id": "00000000000000000000000000000001"]
            if let name { server["name"] = name }
            me["server"] = server
            me["inbox_open"] = inbox
        })
        let store = try #require(shell.sessions)
        for _ in 0 ..< 10000 where store.me == nil {
            await Task.yield()
        }
        try #require(store.me != nil)
        return (shell, desk)
    }

    /// Signed out, the rail offers no company, no Configure and Terminals alone; signed in, the company the server names, its
    /// monogram, every destination, the Inbox's count and the person's initial; signed out again, all of it goes.
    @Test func theCompanyIsTheServersAndShowsOnlyWhileSomeoneIsSignedIn() async throws {
        let shell = try await Self.read(as: AccountPaneTests.someone, server: "Harbor Works", inbox: 3)
        let model = shell.model
        #expect(model.railCompany == Company(name: "Harbor Works", monogram: "HW", named: true) && model.offered == Destination.allCases && model.signedIn)
        #expect(model.inboxCount == 3 && model.account.disc == .initial("U") && model.company.name == "Harbor Works")
        shell.flow.show(nil)
        #expect(model.railCompany == nil && !model.signedIn && model.offered == [.terminals] && model.account == .signedOut)
    }

    /// A company the server names none of is Sail, its monogram S; an admin is offered Name this company, anyone else reads Sail.
    @Test(arguments: [true, false])
    func anUnnamedCompanyIsSailAndOnlyAnAdminIsOfferedAName(admin: Bool) async throws {
        let shell = try await Self.read(as: admin ? Self.admin : AccountPaneTests.someone, server: nil)
        #expect(shell.model.railCompany == .unnamed && shell.model.company.monogram == "S" && shell.model.namesCompany == admin)
    }

    /// The company's tile shows the side panel and its place, from the Account.
    @Test func theTileShowsTheWork() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountPaneTests.someone)
        shell.show(.account)
        try #require(shell.section == .account && shell.channels.isHidden && shell.model.chosen == nil)
        shell.showCompany()
        #expect(shell.section == .work && !shell.channels.isHidden && shell.account.isHidden && shell.model.chosen != nil)
    }

    /// The account's menu offers, signed out, Sign in; signed in, Account, Change server and Sign out. Choosing a theme keeps it,
    /// says it chosen and gives it to the app.
    @Test func theThemeIsTheAccountMenus() throws {
        let shell = try Support.shell(.light)
        var set: [NSAppearance?] = []
        shell.setAppearance = { set.append($0) }
        #expect(shell.model.account.items == [.signIn] && shell.model.theme == .auto)
        shell.theme(.dark)
        #expect(Appearance.stored(in: shell.defaults) == .dark && shell.model.theme == .dark && set.count == 1)
        shell.flow.show(AccountPaneTests.someone)
        #expect(shell.model.account.items == [.account, .changeServer, .signOut])
        shell.theme(.auto)
        #expect(Appearance.stored(in: shell.defaults) == .auto && shell.model.theme == .auto && set.count == 2 && set.last.map { $0 == nil } == true)
    }

    /// Configure's Environment is the chosen channel's: off while no channel is chosen, and on once the person's channel is.
    @Test func configureSaysTheEnvironment() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        #expect(!shell.model.channelChosen && !shell.validateMenuItem(SystemMenu.item("", action: #selector(ShellApp.showEnvironment(_:)), target: shell)))
        let read = try await Self.read(as: AccountPaneTests.someone, server: nil)
        read.showWork()
        #expect(read.model.channelChosen)
    }

    /// Name this company sends the name typed, trimmed, and the server's answer names the company at once, though the read of the
    /// person is older, and stays its name as the store rewrites the rest of the person (a count told by the stream); a refusal is
    /// said in the server's words, the question kept.
    @Test func namingTheCompanySendsItAndSaysARefusal() async throws {
        let (shell, desk) = try await Self.reading(as: Self.admin, server: nil)
        let naming = shell.companies
        var sent: [HTTPRequest] = []
        var answer: Result<Me.Server, SailError> = .failure(.refused(Refusal(code: .known(.badRequest), message: "A name is 1 to 64 characters.", action: nil)))
        naming.send = { endpoint throws(SailError) in
            sent.append(endpoint.request)
            return try answer.get()
        }
        shell.nameCompany()
        #expect(naming.asking && !naming.confirms)
        naming.typed = "  Harbor Works "
        #expect(naming.confirms)
        naming.confirm()
        await naming.sending?.value
        #expect(sent.map(\.body) == [Data(#"{"name":"Harbor Works"}"#.utf8)] && sent.first?.method == .patch && sent.first?.path == "/v1/server")
        #expect(naming.asking && naming.refusal == "A name is 1 to 64 characters." && naming.confirms && shell.model.railCompany == .unnamed)
        answer = .success(Me.Server(id: "00000000000000000000000000000001", name: "Harbor Works"))
        naming.confirm()
        await naming.sending?.value
        #expect(!naming.asking && shell.model.railCompany == Company.named("Harbor Works") && !shell.model.namesCompany)
        let opened = try #require(await desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0), try Wire.frame("inbox-removed", id: 1) { $0["object"] = ["id": "00000000-0000-7000-8000-000000000031", "inbox_open": 2] })
        let store = try #require(shell.sessions)
        for _ in 0 ..< 10000 where store.me?.inboxOpen != 2 {
            await Task.yield()
        }
        try #require(store.me?.inboxOpen == 2, "the stream's count never came")
        #expect(shell.model.railCompany == Company.named("Harbor Works") && shell.model.inboxCount == 2, "the stream's event put the name back")
    }

    /// Cancel ends the question and lets go of a naming under way: its late answer names nothing.
    @Test func cancelLetsGoOfTheNaming() async throws {
        let (shell, _) = try await Self.reading(as: Self.admin, server: nil)
        let naming = shell.companies
        let held = AsyncStream<Void>.makeStream()
        naming.send = { _ throws(SailError) in
            for await _ in held.stream {}
            return Me.Server(id: "00000000000000000000000000000001", name: "Late")
        }
        shell.nameCompany()
        naming.typed = "Late"
        naming.confirm()
        let sending = try #require(naming.sending)
        naming.asking = false
        held.continuation.finish()
        await sending.value
        #expect(naming.sending == nil && !naming.asking && shell.model.railCompany == .unnamed)
    }
}

/// Measured sizes agree within half a point.
func near(_ a: NSSize, _ b: NSSize) -> Bool {
    near(a.width, b.width) && near(a.height, b.height)
}
