import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// Each form says a refused field with the remedy the server's recorded refusal of it carries (WIRE.md 4zzf).
@Suite struct FieldRemedyFormTests {
    private static func recorded(_ name: String, in folder: String = "wire") throws -> SailError {
        SailJSON.refusal(try Wire.answer(name, in: folder, seq: 0), route: name)
    }

    private static let admin = AgentsStanding(admin: true, writes: true, unread: nil)

    private static func agent() -> AgentForm {
        var form = AgentForm(writes: true, channel: "c1", agent: "claude-code", zone: "UTC", channels: ["c1": "deals"])
        form.values.name = "Morning Triage"
        form.values.prompt = "Check."
        return form
    }

    @Test func anAgentsNameIsSaidWithTheNameToTry() throws {
        var form = Self.agent()
        let began = form.save()
        let next = form.next()
        let ask = try #require(next)
        #expect(began)
        form.refused(ask, try Self.recorded("refusal-routine-slug-taken"))
        #expect(form.refusals == [.name: FieldProblem("Agent slug 'morning-triage' already exists.", remedy: "Try 'morning-triage-2'.")])
        let after = form.next()
        #expect(after == nil)
        form.values.name = "Evening Triage"
        #expect(form.refusals.isEmpty, "typing lets the sentence and its remedy go together")
    }

    @Test func anAgentsBudgetIsSaidWithItsBounds() throws {
        var form = Self.agent()
        let began = form.save()
        let next = form.next()
        let ask = try #require(next)
        #expect(began)
        form.refused(ask, try Self.recorded("refusal-routine-bad-budget"))
        #expect(form.refusals[.budget]?.remedy == "Enter a value between 0 (unlimited) and 100000000 cents.")
    }

    @Test func aTriggerIsSaidWithHowToWriteIt() throws {
        var form = Self.agent()
        form.add(TriggerDraft(kind: .schedule, zone: "UTC", channel: "c1"))
        let began = form.save()
        let next = form.next()
        #expect(began && next != nil)
        form.refused(.addTrigger(row: "new-1", routine: "r1", TriggerFields()), try Self.recorded("refusal-routine-trigger-bad-cron"))
        #expect(form.triggers.first?.refusal == FieldProblem(
            "Value 99 out of range [0, 59] in cron minute field.", remedy: "Use a 5-field cron expression: minute hour day month weekday (for example, '0 9 * * 1-5')."
        ))
    }

    @Test func aSkillsSlugIsSaidWithTheOneToTry() throws {
        var form = SkillForm(new: .company, may: SkillMay(.company, standing: Self.admin))
        form.name = "Release Checklist"
        form.typed("Ship.")
        form.touch()
        let write = form.save()
        #expect(write != nil)
        form.refused(try Self.recorded("refusal-skill-slug-taken"))
        #expect(form.refusal(on: .slug) == FieldProblem("Skill slug 'release-checklist' already exists.", remedy: "Try 'release-checklist-2'."))
    }

    @Test func aConnectorsFieldsAreSaidWithWhatToDo() throws {
        var draft = ConnectorDraft(new: .httpAPI, standing: Self.admin)
        draft.name = "Stripe API"
        draft.hosts = "api.stripe.com"
        draft.key = "sk_test"
        let write = draft.save()
        #expect(write != nil)
        draft.refused(try Self.recorded("refusal-connector-slug-taken", in: "wire-next"))
        #expect(draft.refusals == [.slug: FieldProblem("Connector slug 'stripe-api' already exists in this company scope.", remedy: "Try 'stripe-api-2'.")] && draft.refusal == nil)
        draft.name = "Stripe Two"
        let second = draft.save()
        #expect(second != nil)
        draft.refused(try Self.recorded("refusal-connector-bad-hosts", in: "wire-next"))
        #expect(draft.refusals[.hosts]?.remedy?.hasPrefix("Use bare public hostnames") == true)
    }

    @Test func aFieldAConnectorsFormDoesNotShowKeepsItsRemedyUnderTheForm() {
        var draft = ConnectorDraft(new: .httpAPI, standing: Self.admin)
        draft.name = "Stripe"
        draft.hosts = "api.stripe.com"
        draft.key = "sk_test"
        let write = draft.save()
        #expect(write != nil)
        draft.refused(.refused(Refusal(code: .known(.invalidRequest), message: "Whole.", fieldErrors: [FieldError(field: "tool_policies", message: "A map.", remedy: "Send a map.")])))
        #expect(draft.refusal == FieldProblem("A map.", remedy: "Send a map."))
    }

    @Test func anEnrolmentIsSaidWithWhatToDo() throws {
        var draft = RunnerEnrollDraft(standing: Self.admin)
        draft.name = "mac-studio"
        let sent = draft.enroll()
        #expect(sent != nil)
        let shown = draft.enrolled(.failure(try Self.recorded("refusal-runner-bad-max-computers", in: "wire-next")))
        #expect(shown == nil)
        #expect(draft.refusal == FieldProblem("max_computers must be between 1 and 1024.", remedy: "Enter a whole number between 1 and 1024 (default is 16)."))
    }

    @Test func anOAuthAppIsSaidWithWhatToDo() {
        var draft = OAuthAppDraft(provider: .googleWorkspace, standing: Self.admin)
        draft.read(.success(OAuthApps(oauthApps: [])))
        draft.clientID = "id"
        draft.secret = "secret"
        draft.redirect = "nope"
        let write = draft.save()
        #expect(write != nil)
        draft.saved(.failure(.refused(Refusal(code: .known(.invalidRequest), message: "Not an address.", fieldErrors: [FieldError(field: "redirect_base_url", message: "Not an address.", remedy: "Use https://.")]))))
        #expect(draft.refusal == FieldProblem("Not an address.", remedy: "Use https://."))
    }
}
