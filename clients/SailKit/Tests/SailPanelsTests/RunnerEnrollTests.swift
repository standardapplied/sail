import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailSession
import Testing

private let admin = AgentsStanding(admin: true, writes: true)
private let member = AgentsStanding(admin: false, writes: true)
private let bob = "fde_00000000000000000000000000000002"

/// Enrolling a machine (its token shown once, then held nowhere) and a machine's page with Revoke: never the server itself, never
/// another person's Mac, a cloud server an admin's.
@Suite struct RunnerEnrollTests {
    private func enrolled(_ name: String) throws -> RunnerEnrolled {
        try ConfigurePanelModelTests.read(try .enrollRunner(RunnerEnroll(name: "m", kind: .mac)), name)
    }

    private func runners() throws -> [CompanyRunner] {
        let local = try ConfigurePanelModelTests.read(.runners, "runners-with-local").runners
        let recorded = try ConfigurePanelModelTests.read(.runners, "runners").runners
        return local + recorded
    }

    @Test func aMemberEnrollsAMacAndAnAdminACloudServerToo() {
        #expect(RunnerEnrollDraft(standing: member).offered == [.mac])
        #expect(RunnerEnrollDraft(standing: admin).offered == [.mac, .cloud])
        #expect(RunnerEnrollDraft(standing: AgentsStanding(admin: true, writes: false)).offered.isEmpty)
        var draft = RunnerEnrollDraft(standing: member)
        draft.kind = .cloud
        draft.name = "eu"
        let sent = draft.enroll()
        #expect(!draft.allowed && !draft.enrolls && sent == nil)
        #expect(RunnerEnrollDraft.title(.cloud) == "A cloud server" && RunnerEnrollDraft.title(.mac) == "A Mac")
        #expect(RunnerEnrollDraft.said(.mac) == ConnectorWords.enrollMacSaid && RunnerEnrollDraft.said(.cloud) == ConnectorWords.enrollCloudSaid)
        #expect(RunnerEnrollDraft.said(.local) == "This server" && RunnerEnrollDraft.title(.local) == "This server")
        #expect(RunnerEnrollDraft.namePrompt(.cloud) != RunnerEnrollDraft.namePrompt(.mac), "a name of the kind's own sort")
        #expect(FormLeaving.unsaved == FormLeaving(title: FormWords.leave, said: FormWords.leaveSaid, leave: FormWords.discard, stay: FormWords.keepEditing))
        #expect(ConnectorWords.tokenLeave != .unsaved, "leaving a token shown once is asked in its own words")
    }

    @Test func anEnrolmentSendsItsNameAndKindAndHandsTheTokenToItsSheetAlone() throws {
        var draft = RunnerEnrollDraft(standing: admin)
        #expect(!draft.enrolls && !draft.holdsUnsaved)
        draft.kind = .cloud
        draft.name = "  hetzner-eu-2 "
        #expect(draft.holdsUnsaved)
        let sent = draft.enroll(), twice = draft.enroll()
        #expect(sent == RunnerEnroll(name: "hetzner-eu-2", kind: .cloud))
        #expect(draft.step == .enrolling && twice == nil, "one at a time")
        #expect(draft.holdsUnsaved, "an enrolment on its way holds its token's only showing")
        let shown = try #require(draft.enrolled(.success(try enrolled("runner-enrolled-cloud"))))
        let prefixed = shown.token.hasPrefix("sail_run_")
        #expect(shown.name == "hetzner-eu-2" && prefixed && shown.connectURL == "wss://sail.example.com/v1/runner/connect")
        #expect(shown.use == ConnectorWords.commandUse && shown.shownOnce == ConnectorWords.commandShownOnce && draft.name.isEmpty && draft.step == .editing)
        let whole = shown.command == "SAIL_RUNNER_TOKEN='\(shown.token)' sail runner connect --url 'wss://sail.example.com/v1/runner/connect' --kind cloud_incus"
        let drawn = shown.maskedCommand == "SAIL_RUNNER_TOKEN='\(shown.masked)' sail runner connect --url 'wss://sail.example.com/v1/runner/connect' --kind cloud_incus"
        #expect(whole && drawn, "the server's command whole for its copy, the token masked where it is drawn")
        let kept = String(reflecting: draft).contains(shown.token) || String(describing: Mirror(reflecting: draft).children.map(\.value)).contains(shown.token)
        #expect(!kept, "the form keeps no token")
        let said = [String(describing: shown), String(reflecting: shown), String(describing: Mirror(reflecting: shown).children.map(\.value))]
        let leaked = said.contains { $0.contains(shown.token) }
        #expect(!leaked, "nothing it describes or reflects holds the token")
        let again = draft.enroll()
        #expect(again == nil, "with no name typed again there is no second enrolment, so no second showing")
        var noAddress = try enrolled("runner-enrolled-mac")
        noAddress = RunnerEnrolled(runner: noAddress.runner, runnerToken: noAddress.runnerToken, connectURL: "")
        let off = RunnerTokenShown(noAddress)
        #expect(off.connectURL == nil && off.command == nil && off.maskedCommand == nil)
        #expect(off.use == ConnectorWords.tokenUseNoAddress && off.shownOnce == ConnectorWords.tokenShownOnce)
        let tunnelled = RunnerEnrolled(runner: noAddress.runner, runnerToken: noAddress.runnerToken, connectURL: "wss://a")
        #expect(RunnerTokenShown(tunnelled).use == ConnectorWords.tokenUse)
        let odd = RunnerEnrolled(runner: noAddress.runner, runnerToken: noAddress.runnerToken, connectCommand: "connect_it other-secret")
        #expect(RunnerTokenShown(odd).maskedCommand?.contains("other-secret") == false, "a command not holding the token as sent is not drawn")
    }

    @Test func aRefusedEnrolmentIsTheServersWordsAndTheNameStays() {
        var draft = RunnerEnrollDraft(standing: admin)
        draft.kind = .cloud
        draft.name = "unauthorized-cloud"
        _ = draft.enroll()
        draft.unsent()
        #expect(draft.step == .editing && draft.enrolls)
        _ = draft.enroll()
        let shown = draft.enrolled(.failure(.refused(Refusal(code: .known(.forbiddenAdminOnly), message: "Only an admin may manage people."))))
        #expect(shown == nil && draft.refusal == FieldProblem("Only an admin may manage people.") && draft.name == "unauthorized-cloud")
        draft.name = "other"
        #expect(draft.refusal == nil, "typing lets the refusal go")
    }

    @Test func theServerItselfIsNeverRevokedNorAnotherPersonsMac() throws {
        let list = try runners()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let local = RunnerPageModel("local", read: .read(list), standing: admin, me: bob, now: now)
        #expect(local.state == .shown && local.title == "This server" && local.kind.isEmpty && !local.revocable, "its name says what it is")
        #expect(local.facts.map(\.title) == ["Status", "Sandboxes", "System"] && local.facts.map(\.value) == ["Online", "0 of 16 sandboxes running", "linux amd64"])
        let cloud = RunnerPageModel("run_00000000000070008000000000000001", read: .read(list), standing: admin, me: bob, revoking: true, now: now)
        #expect(cloud.kind == "Cloud server" && cloud.revocable && cloud.revoking && cloud.revokeAsk == "Revoke cloud-eu-1?")
        #expect(!RunnerPageModel("run_00000000000070008000000000000001", read: .read(list), standing: member, me: bob, now: now).revocable, "a cloud server is an admin's")
        let adasMac = "run_00000000000070008000000000000002"
        #expect(RunnerPageModel(adasMac, read: .read(list), standing: admin, me: "fde_00000000000000000000000000000001", now: now).revocable)
        let notMine = RunnerPageModel(adasMac, read: .read(list), standing: admin, me: bob, refusal: "No.", now: now)
        #expect(notMine.kind == "Your Mac" && !notMine.revocable && notMine.refusal == nil, "another person's Mac, even to an admin")
    }

    @Test func itIsReadFailedOrGoneAndSaysWhenLastHeardFrom() throws {
        #expect(RunnerPageModel("x", read: nil, standing: admin, me: nil, now: .now).state == .reading)
        let failed = SailError.unreachable("down")
        #expect(RunnerPageModel("x", read: .failed(failed), standing: admin, me: nil, now: .now).state == .failed(failed.description, mayTryAgain: failed.mayTryAgain))
        #expect(RunnerPageModel("x", read: .read(try runners()), standing: admin, me: nil, now: .now).state == .gone)
        let seen = Date(timeIntervalSince1970: 1_000_000)
        let mac = CompanyRunner(id: "m", name: "m", kind: .known(.mac), status: .known(.offline), activeComputers: 0, maxComputers: 2, lastSeen: seen)
        let page = RunnerPageModel("m", read: .read([mac]), standing: member, me: bob, revoking: true, refusal: "No.", now: seen.addingTimeInterval(7200), timeZone: TimeZone(identifier: "UTC") ?? .current)
        #expect(page.facts.last?.title == "Last heard from" && page.facts.last?.value == "Today at 13:46")
        #expect(!page.revocable && !page.revoking && page.refusal == nil, "a Mac whose owner is not said is never revoked here")
        let mine = CompanyRunner(id: "m", name: "m", kind: .known(.mac), status: .known(.offline), activeComputers: 0, maxComputers: 2, ownerID: bob)
        let own = RunnerPageModel("m", read: .read([mine]), standing: member, me: bob, revoking: true, refusal: "No.", now: seen)
        #expect(own.revocable && own.revoking && own.refusal == "No.")
        #expect(!RunnerPageModel("m", read: .read([mine]), standing: member, me: nil, now: seen).revocable, "nor by one whose own id is not known")
        let odd = CompanyRunner(id: "o", name: "o", kind: .unknown("gpu"), status: .known(.online), activeComputers: 0, maxComputers: 1)
        #expect(!RunnerPageModel("o", read: .read([odd]), standing: admin, me: bob, now: .now).revocable)
    }
}
