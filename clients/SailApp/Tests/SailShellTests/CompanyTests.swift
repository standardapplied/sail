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
            me["inbox_open"] = inbox + 1
            me["inbox_needs_you"] = inbox
        })
        let store = try #require(shell.sessions)
        for _ in 0 ..< 10000 where store.me == nil {
            await Task.yield()
        }
        try #require(store.me != nil)
        return (shell, desk)
    }

    /// Signed out, the rail offers no company, no Configure and Terminals alone; signed in, the company the server names, its
    /// monogram, every destination, the Inbox's count of what needs the person (I19, not every open item) and the person's initial;
    /// signed out again, all of it goes.
    @Test func theCompanyIsTheServersAndShowsOnlyWhileSomeoneIsSignedIn() async throws {
        let shell = try await Self.read(as: AccountModelTests.someone, server: "Harbor Works", inbox: 3)
        let model = shell.model
        #expect(model.railCompany == Company(name: "Harbor Works", monogram: "HW", named: true) && model.offered == Destination.allCases && model.signedIn)
        #expect(model.inboxCount == 3 && model.account.disc == .initial("U") && model.company.name == "Harbor Works")
        shell.flow.show(nil)
        #expect(model.railCompany == nil && !model.signedIn && model.offered == [.terminals] && model.account == .signedOut)
    }

    /// The Dock tile says the server's count of what needs the person, nothing for none, and nothing again once no one is signed in; it
    /// is set only as the count changes.
    @Test func theDockTileSaysWhatNeedsThePersonAndNothingOnceSignedOut() async throws {
        let (shell, desk, _) = try ChannelsViewTests.shell()
        var set: [String?] = []
        shell.setBadge = { set.append($0) }
        shell.flow.show(AccountModelTests.someone)
        let me = try #require(await desk.asked.next())
        me.answer(try Wire.answer("me", seq: 0) { me in
            me["server"] = ["id": "00000000000000000000000000000001"]
            me["inbox_open"] = 5
            me["inbox_needs_you"] = 3
        })
        let store = try #require(shell.sessions)
        for _ in 0 ..< 10000 where store.me == nil {
            await Task.yield()
        }
        try #require(store.me != nil)
        #expect(store.appBadge == 3 && set == ["3"])
        shell.showTheCompany()
        #expect(set == ["3"], "the same count was set again")
        shell.flow.show(nil)
        #expect(set == ["3", nil])
    }

    /// A terminal that asks for the person is in the Dock's count and not in the Inbox's, whose own count stays what needs the person
    /// there.
    @Test func aTerminalThatAsksIsInTheDockTilesCountAndNotTheInboxs() async throws {
        let (shell, desk, _) = try ChannelsViewTests.shell()
        var set: [String?] = []
        shell.setBadge = { set.append($0) }
        shell.flow.show(AccountModelTests.someone)
        let me = try #require(await desk.asked.next())
        me.answer(try Wire.answer("me-badge-count", in: "wire-next", seq: 0))
        let store = try #require(shell.sessions)
        for _ in 0 ..< 10000 where store.me == nil {
            await Task.yield()
        }
        try #require(store.me != nil)
        #expect(shell.model.inboxCount == 1 && set == ["2"])
    }

    /// A company the server names none of is Sail, its monogram S; an admin is offered Name this company, anyone else reads Sail.
    @Test(arguments: [true, false])
    func anUnnamedCompanyIsSailAndOnlyAnAdminIsOfferedAName(admin: Bool) async throws {
        let shell = try await Self.read(as: admin ? Self.admin : AccountModelTests.someone, server: nil)
        #expect(shell.model.railCompany == .unnamed && shell.model.company.monogram == "S" && shell.model.namesCompany == admin)
    }

    /// The company's tile shows the side panel and its place, from the Account.
    @Test func theTileShowsTheWork() throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.show(.account)
        try #require(shell.section == .account && shell.channels.isHidden && shell.model.chosen == nil)
        shell.showCompany()
        #expect(shell.section == .work && !shell.channels.isHidden && shell.accountPane.isHidden && shell.model.chosen != nil)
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
        shell.flow.show(AccountModelTests.someone)
        #expect(shell.model.account.items == [.account, .changeServer, .signOut])
        shell.theme(.auto)
        #expect(Appearance.stored(in: shell.defaults) == .auto && shell.model.theme == .auto && set.count == 2 && set.last.map { $0 == nil } == true)
    }

    /// A server body as `PATCH /v1/server` and `PUT` and `DELETE /v1/server/logo` answer it (WIRE.md 4n; no recorded example of the
    /// logo's writes exists, so these are typed by hand).
    static func server(name: String? = nil, logo etag: String? = nil) -> HTTPResponse {
        var body: [String: Any] = ["id": "00000000000000000000000000000001", "schema_version": 1]
        if let name { body["name"] = name }
        if let etag { body["logo"] = ["url": "/v1/server/logo", "etag": etag] }
        return HTTPResponse(status: 200, body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    /// The server's refusal, as its envelope says it.
    static func refused(_ status: Int, _ code: String, _ message: String) -> HTTPResponse {
        HTTPResponse(status: status, body: Data(#"{"error":{"code":"\#(code)","message":"\#(message)"}}"#.utf8))
    }

    /// A shell read as Uday, an admin, of a company the server names none of, its company's writes sent to a desk of their own.
    static func writing() async throws -> (shell: ShellApp, desk: StreamDesk, writes: StreamDesk) {
        let (shell, desk) = try await Self.reading(as: Self.admin, server: nil)
        let writes = StreamDesk()
        shell.companies.reach = { SailClient(transport: writes, token: "test") }
        return (shell, desk, writes)
    }

    /// Name this company, in Home's title, opens Configure on the company, its name's field taking the keys.
    @Test func nameThisCompanyOpensConfiguresCompany() async throws {
        let shell = try await Self.read(as: Self.admin, server: nil)
        shell.showWork()
        try #require(shell.model.namesCompany)
        shell.nameCompany()
        #expect(shell.model.chosen == .configure && shell.currentPlace == .configure(.company) && shell.channels.configurePages.company.renaming)
    }

    /// The name typed is sent trimmed, and the server's answer names the company at once, though the read of the person is older, and
    /// stays its name as the store rewrites the rest of the person (a count told by the stream); a refusal is said in the server's
    /// words under the name, which stays; Escape and the name it has send nothing.
    @Test func renamingTheCompanySendsItAndSaysARefusal() async throws {
        let (shell, desk, writes) = try await Self.writing()
        let page = shell.channels.configurePages.company
        page.beginRename()
        page.rename(nil)
        page.beginRename()
        page.rename("   ")
        #expect(!page.renaming && page.nameSent == nil, "Escape or nothing typed sent a name")
        page.beginRename()
        page.rename("  Harbor Works ")
        #expect(!page.renaming && page.naming == "Harbor Works")
        var asked = try #require(await writes.asked.next())
        #expect(asked.line == "PATCH /v1/server" && asked.request.body == Data(#"{"name":"Harbor Works"}"#.utf8))
        page.beginRename()
        #expect(!page.renaming, "a second naming was begun while one is on its way")
        asked.answer(Self.refused(422, "invalid_request", "A name is 1 to 64 characters."))
        await page.nameSent?.value
        #expect(page.naming == nil && page.nameRefused == "A name is 1 to 64 characters." && shell.model.railCompany == .unnamed)
        page.beginRename()
        page.rename("Harbor Works")
        asked = try #require(await writes.asked.next())
        asked.answer(Self.server(name: "Harbor Works"))
        await page.nameSent?.value
        #expect(page.nameRefused == nil && shell.model.railCompany == Company.named("Harbor Works") && !shell.model.namesCompany)
        page.beginRename()
        page.rename("Harbor Works")
        #expect(writes.requests.withLock { $0.count } == 2, "the name it has was sent again")
        let opened = try #require(await desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0), try Wire.frame("inbox-removed", id: 1) {
            $0["object"] = ["id": "00000000-0000-7000-8000-000000000031", "inbox_open": 2, "inbox_needs_you": 2]
        })
        let store = try #require(shell.sessions)
        for _ in 0 ..< 10000 where store.me?.inboxOpen != 2 {
            await Task.yield()
        }
        try #require(store.me?.inboxOpen == 2, "the stream's count never came")
        #expect(shell.model.railCompany == Company.named("Harbor Works") && shell.model.inboxCount == 2, "the stream's event put the name back")
    }

    /// A name field that ends once its renaming was let go (another person signed in, the field still standing) sends nothing; a
    /// write of the logo is not begun while a naming is on its way, nor a naming while the logo is written.
    @Test func aNameFieldLetGoSendsNothingAndWritesGoOneAtATime() async throws {
        let (shell, _, writes) = try await Self.writing()
        let page = shell.channels.configurePages.company
        page.beginRename()
        page.forget()
        page.rename("Typed before")
        #expect(page.naming == nil && page.nameSent == nil && writes.requests.withLock { $0.isEmpty })
        page.beginRename()
        page.rename("Harbor Works")
        page.removeLogo()
        page.setLogo(try CompanyLogoTests.png(side: 64))
        #expect(page.logoWrite == nil && page.logoSent == nil)
        let asked = try #require(await writes.asked.next())
        asked.answer(Self.server(name: "Harbor Works"))
        await page.nameSent?.value
        page.removeLogo()
        page.beginRename()
        #expect(page.logoWrite == .removing && !page.renaming)
    }

    /// A picked image is sent as the square PNG the server takes, and the server's answer has the rail's tile read the logo it
    /// names; Remove clears it and the tile says the monogram again.
    @Test func theLogoIsSetAndRemovedAndTheTileFollows() async throws {
        let (shell, _, writes) = try await Self.writing()
        let png = try CompanyLogoTests.png(side: 640)
        var logoReads = 0
        shell.logo.send = { _ throws(SailError) in
            logoReads += 1
            return png
        }
        let page = shell.channels.configurePages.company
        page.setLogo(try LogoImageTests.png(width: 900, height: 600))
        #expect(page.logoWrite == .setting)
        var asked = try #require(await writes.asked.next())
        let sent = try #require(asked.request.body.flatMap(NSBitmapImageRep.init(data:)))
        #expect(asked.line == "PUT /v1/server/logo" && asked.request.headers["Content-Type"] == "image/png" && sent.pixelsWide == 512 && sent.pixelsHigh == 512)
        asked.answer(Self.server(logo: "e1"))
        await page.logoSent?.value
        await shell.logo.reading?.value
        #expect(page.logoWrite == nil && page.logoRefused == nil && shell.model.logo != nil && logoReads == 1)
        page.removeLogo()
        asked = try #require(await writes.asked.next())
        #expect(asked.line == "DELETE /v1/server/logo" && asked.request.body == nil)
        asked.answer(Self.server())
        await page.logoSent?.value
        #expect(shell.model.logo == nil && page.logoWrite == nil)
    }

    /// The server's refusal of a logo is said under it, in its words, and the tile keeps what it showed; a file that cannot be a
    /// logo is refused before anything is sent.
    @Test func aLogoRefusedIsSaid() async throws {
        let (shell, _, writes) = try await Self.writing()
        let page = shell.channels.configurePages.company
        page.setLogo(Data("not an image".utf8))
        #expect(page.logoWrite == .setting, "the logo is not under way from the press")
        await page.logoSent?.value
        #expect(page.logoRefused == LogoImage.Refusal.notAnImage.said && page.logoWrite == nil && writes.requests.withLock { $0.isEmpty })
        let gone = FileManager.default.temporaryDirectory.appendingPathComponent("sail-no-logo-\(UUID().uuidString).png")
        page.chose(.success(gone))
        await page.logoSent?.value
        #expect(page.logoRefused == LogoImage.Refusal.notAnImage.said && page.logoWrite == nil && writes.requests.withLock { $0.isEmpty }, "a file that cannot be read was sent")
        page.setLogo(try CompanyLogoTests.png(side: 64))
        let asked = try #require(await writes.asked.next())
        asked.answer(Self.refused(413, "payload_too_large", "A logo is at most 256 KiB."))
        await page.logoSent?.value
        #expect(page.logoRefused == "A logo is at most 256 KiB." && page.logoWrite == nil && shell.model.logo == nil)
        page.chooseLogo()
        #expect(page.choosingFile && page.logoRefused == nil)
    }

    /// An answer that comes once the person signed out and in again (the connection deaf to the page's letting go), over the same
    /// server as read, changes nothing, and the page forgets what it was doing.
    @Test func anAnswerForAPersonGoneChangesNothing() async throws {
        let (shell, desk, writes) = try await Self.writing()
        writes.deaf.withLock { $0 = true }
        let page = shell.channels.configurePages.company
        page.beginRename()
        page.rename("Late")
        let asked = try #require(await writes.asked.next())
        let sending = try #require(page.nameSent)
        shell.flow.show(nil)
        #expect(page.naming == nil && !page.renaming)
        shell.flow.show(Self.admin)
        var me = try #require(await desk.asked.next())
        while me.line != "GET /v1/me" { me = try #require(await desk.asked.next()) }
        me.answer(try Wire.answer("me", seq: 0) { $0["server"] = ["id": "00000000000000000000000000000001"] })
        let store = try #require(shell.sessions)
        try #require(await Support.until(10) { store.me != nil })
        asked.answer(Self.server(name: "Late"))
        await sending.value
        #expect(shell.companies.company == .unnamed && page.naming == nil && page.nameRefused == nil)
    }
}

/// Measured sizes agree within half a point.
func near(_ a: NSSize, _ b: NSSize) -> Bool {
    near(a.width, b.width) && near(a.height, b.height)
}
