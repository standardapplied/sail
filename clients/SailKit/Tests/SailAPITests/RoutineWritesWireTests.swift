import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The recorded routine, triggers and grants a company agent's page writes (WIRE.md 4zzd AE1–AE3), as the wire tests send them.
enum RoutineGoldens {
    static let routine = "00000000-0000-7000-8000-000000000200"
    static let read = "00000000-0000-7000-8000-000000000146"
    static let granted = "00000000-0000-7000-8000-000000000072"
    static let knowing = "00000000-0000-7000-8000-000000000190"
    static let refusedGrant = "00000000-0000-7000-8000-000000000207"
    static let schedule = "00000000-0000-7000-8000-000000000202", event = "00000000-0000-7000-8000-000000000203"
    static let webhook = "00000000-0000-7000-8000-000000000204", manual = "00000000-0000-7000-8000-000000000205"
    static let ops = "00000000-0000-7000-8000-000000000197"

    /// `routine-created`'s request: every field a new agent's page may send.
    static var created: RoutineFields {
        var fields = RoutineFields()
        fields.slug = "morning-triage"
        fields.name = "Morning Triage"
        fields.description = "Summarize open ops incidents every weekday morning."
        fields.channelID = ops
        fields.trigger = .schedule
        fields.schedule = "0 9 * * 1-5"
        fields.timezone = "America/Chicago"
        fields.prompt = "Review #ops open threads and post a concise morning digest."
        fields.agent = "claude-code"
        fields.threadMode = .reuseThread
        fields.approvalPolicy = .askOutbound
        fields.budgetCents = 400
        fields.dailyBudgetCents = 2000
        fields.enabled = true
        fields.runtimeKind = .helios
        fields.model = "claude-sonnet-4-6"
        fields.instructions = "Always prioritize customer-impacting incidents first."
        fields.precheckCommand = "test -s /tmp/ops-queue"
        fields.silentOnNoop = false
        return fields
    }

    /// `routine-updated`'s request: only what changed, a precheck command cleared by `""`.
    static var updated: RoutineFields {
        var fields = RoutineFields()
        fields.approvalPolicy = .askAll
        fields.budgetCents = 600
        fields.dailyBudgetCents = 3000
        fields.description = "Updated weekday ops triage digest."
        fields.instructions = "Lead with P1 customer outages, then P2 regressions."
        fields.model = "claude-opus-4-6"
        fields.name = "Ops Morning Triage"
        fields.precheckCommand = ""
        fields.prompt = "Summarize open #ops threads and flag stalled P1 items."
        fields.schedule = "30 8 * * 1-5"
        fields.silentOnNoop = true
        fields.timezone = "America/New_York"
        return fields
    }

    /// A refused create of the recorded refusals: `agent`, `channel_id`, `name`, `prompt`, `slug`, `trigger_kind` and what else it set.
    static func refused(_ slug: String, name: String, prompt: String, channel: String = ops, trigger: Routine.Trigger = .manual, cron: String? = nil, budget: Int? = nil) -> RoutineFields {
        var fields = RoutineFields()
        fields.slug = slug
        fields.name = name
        fields.prompt = prompt
        fields.channelID = channel
        fields.agent = "claude-code"
        fields.trigger = trigger
        fields.schedule = cron
        fields.budgetCents = budget
        return fields
    }

    static var scheduled: TriggerFields {
        var fields = TriggerFields()
        fields.kind = .schedule
        fields.schedule = "0 17 * * 5"
        fields.timezone = "America/Chicago"
        return fields
    }

    static var evented: TriggerFields {
        var fields = TriggerFields()
        fields.kind = .event
        fields.event = .known(.taskChanged)
        fields.eventChannelID = ops
        fields.eventStage = "in_review"
        return fields
    }

    static var webhooked: TriggerFields {
        var fields = TriggerFields()
        fields.kind = .webhook
        return fields
    }

    static var byHand: TriggerFields {
        var fields = TriggerFields()
        fields.kind = .manual
        fields.promptOverride = "Run an ad-hoc ops sweep."
        return fields
    }

    /// `refusal-routine-not-owner`'s request: a rename alone.
    static func named(_ name: String) -> RoutineFields {
        var fields = RoutineFields()
        fields.name = name
        return fields
    }

    static var badCron: TriggerFields {
        var fields = TriggerFields()
        fields.kind = .schedule
        fields.schedule = "99 99 * * *"
        return fields
    }

    /// An event the server does not know, sent as recorded to be refused.
    static var unknownEvent: TriggerFields {
        var fields = TriggerFields()
        fields.kind = .event
        fields.event = .unknown("channel.deleted")
        return fields
    }

    static var retimed: TriggerFields {
        var fields = TriggerFields()
        fields.enabled = false
        fields.schedule = "0 18 * * 5"
        fields.timezone = "UTC"
        return fields
    }
}

/// What the wire tests of ChannelWireTests do not hold of a routine's writes: the secret said nowhere but where it is revealed, the
/// fields a change leaves out not sent, and the recorded refusals decoded where the page says them.
@Suite struct RoutineWritesWireTests {
    private func served(_ name: String) throws -> SailClient {
        SailClient(transport: RecordedServer([try Exchange(name, in: "wire")]), token: "tok")
    }

    @Test func aWebhooksSecretComesOnceAndSaysNothingOfItselfWherePrinted() async throws {
        let made = try await served("routine-trigger-webhook-created").send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.webhooked))
        let secret = try #require(made.secret)
        #expect(secret.revealed == "whsec_00000000000000000000000000000001")
        #expect(!"\(made)".contains(secret.revealed) && !String(reflecting: made).contains(secret.revealed))
        #expect(!"\(secret)".contains("0001") && Mirror(reflecting: secret).children.isEmpty)
        #expect(made.trigger.kind == .known(.webhook) && made.trigger.hasWebhookSecret == true)
    }

    /// WIRE's prose wraps a made routine and trigger (`{ routine|trigger, webhook_secret? }`); the recording is flat: both are read.
    @Test func aMadeRoutineAndTriggerAreReadFlatAsRecordedAndWrappedAsWiresProseSaysThem() async throws {
        let flat = try await served("routine-created").send(try .createRoutine(RoutineGoldens.created))
        let created = try Exchange("routine-created", in: "wire")
        let wrapped = try wrapping(created, under: "routine", keeping: ["schema_version"])
        let read = try await SailClient(transport: RecordedServer([wrapped]), token: "tok").send(try .createRoutine(RoutineGoldens.created))
        #expect(read == flat && read.routine.slug == "morning-triage")
        let hook = try wrapping(try Exchange("routine-trigger-webhook-created", in: "wire"), under: "trigger", keeping: ["schema_version", "webhook_secret"])
        let made = try await SailClient(transport: RecordedServer([hook]), token: "tok").send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.webhooked))
        let recorded = try await served("routine-trigger-webhook-created").send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.webhooked))
        #expect(made == recorded && made.secret?.revealed == "whsec_00000000000000000000000000000001")
    }

    /// `exchange`'s answer as WIRE's prose words it: its fields under `key`, but for `kept` beside them.
    private func wrapping(_ exchange: Exchange, under key: String, keeping kept: Set<String>) throws -> Exchange {
        let body = try #require(try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any])
        let inner = body.filter { !kept.contains($0.key) }
        var wrapped = try exchange.altered(at: [key], to: inner)
        for name in inner.keys { wrapped = try wrapped.altered(at: [name], to: nil) }
        return wrapped
    }

    @Test func aTriggerOtherThanAWebhooksComesWithNoSecret() async throws {
        let made = try await served("routine-trigger-schedule-created").send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.scheduled))
        #expect(made.secret == nil && made.trigger.scheduleCron == "0 17 * * 5" && made.trigger.timezone == "America/Chicago")
    }

    @Test func aChangeOfNothingIsEmptyAndSendsNoKey() throws {
        #expect(RoutineFields().isEmpty && TriggerFields().isEmpty)
        let request = try Endpoint.changeRoutine("r", RoutineFields()).request
        #expect(String(data: request.body ?? Data(), encoding: .utf8) == "{}")
        var named = RoutineFields()
        named.name = "Deal Desk"
        #expect(!named.isEmpty)
        #expect(String(data: try Endpoint.changeRoutine("r", named).request.body ?? Data(), encoding: .utf8) == #"{"name":"Deal Desk"}"#)
    }

    @Test func theRoutineReadWholeSaysWhatItsPageEdits() async throws {
        let read = try await served("routine-get").send(.routine(RoutineGoldens.read))
        #expect(read.slug == "ops-brief" && read.prompt == "Summarize open ops work." && read.approvalPolicy == .known(.askOutbound))
        #expect(read.trigger == .known(.schedule) && read.schedule == "0 9 * * 1-5" && read.timezone == "UTC" && read.budgetCents == 250)
        #expect(read.instructions == nil && read.model == nil && read.runtimeKind == nil && read.threadMode == .known(.newThread))
    }

    @Test func aGrantNamesItsChannelAndWhatItAllows() async throws {
        let granted = try await served("routine-grant-knowledge-read").send(try .grant(.knowledgeRead, in: "00000000-0000-7000-8000-000000000182", toRoutine: RoutineGoldens.knowing))
        #expect(granted.action == .known(.knowledgeRead) && granted.channelName == "sales")
        let listed = try await served("routine-grants").send(.grants(ofRoutine: RoutineGoldens.granted))
        #expect(listed.grants.map(\.action) == [.known(.postMessage)] && listed.grants.map(\.channelName) == ["sales"])
    }

    @Test func theRefusalsAreTheServersWordsWithTheirCodes() async throws {
        let slug = try served("refusal-routine-slug-taken")
        let message = "Agent slug 'morning-triage' already exists."
        let refusal = Refusal(code: .known(.conflict), message: message, fieldErrors: [FieldError(field: "slug", message: message, remedy: "Try 'morning-triage-2'.")])
        await #expect(throws: SailError.refused(refusal)) {
            _ = try await slug.send(try .createRoutine(RoutineGoldens.refused("morning-triage", name: "Duplicate", prompt: "Duplicate slug check.")))
        }
    }

    @Test func aBadCronIsRefusedInTheServersWords() async throws {
        let trigger = try served("refusal-routine-trigger-bad-cron")
        let fields = RoutineGoldens.badCron
        let message = "Value 99 out of range [0, 59] in cron minute field."
        let refusal = Refusal(code: .known(.invalidRequest), message: message, fieldErrors: [FieldError(
            field: "schedule_cron", message: message, remedy: "Use a 5-field cron expression: minute hour day month weekday (for example, '0 9 * * 1-5')."
        )])
        await #expect(throws: SailError.refused(refusal)) {
            _ = try await trigger.send(try .addTrigger(toRoutine: RoutineGoldens.routine, fields))
        }
    }
}
