import Foundation
import SailAPI
@testable import SailPanels
import Testing

/// A trigger as the sheet edits it: each preset mapped to five cron fields on the client, a cron read back to the preset it means, a
/// custom cron checked for five fields before it is sent, a create's and a change's fields, and its row's words.
@Suite struct AgentFormTriggerTests {
    private func schedule(_ preset: SchedulePreset, hour: Int = 9, minute: Int = 0, day: Int = 1) -> TriggerDraft {
        var draft = TriggerDraft(kind: .schedule, zone: "America/Chicago", channel: nil)
        (draft.preset, draft.hour, draft.minute, draft.weekday) = (preset, hour, minute, day)
        return draft
    }

    private func read(_ cron: String) throws -> TriggerDraft {
        try #require(TriggerDraft(AgentFormTests.trigger("t", kind: .schedule, cron: cron), zone: "UTC"))
    }

    @Test func eachPresetIsFiveCronFields() {
        #expect(schedule(.hourly).schedule == "0 * * * *")
        #expect(schedule(.daily, hour: 7, minute: 30).schedule == "30 7 * * *")
        #expect(schedule(.weekdays).schedule == "0 9 * * 1-5")
        #expect(schedule(.weekly, hour: 17, day: 5).schedule == "0 17 * * 5")
        var custom = schedule(.custom)
        custom.cron = "  */15   9-17 * *  1-5 "
        #expect(custom.schedule == "*/15 9-17 * * 1-5" && custom.problem == nil)
        #expect(TriggerDraft(kind: .manual, zone: "UTC", channel: nil).schedule == nil)
        #expect(SchedulePreset.daily.asksTime && !SchedulePreset.hourly.asksTime && !SchedulePreset.custom.asksTime)
    }

    @Test func aCronIsReadBackToThePresetItMeansElseKeptAsCustom() throws {
        #expect(try read("0 * * * *").preset == .hourly)
        let daily = try read("45 6 * * *")
        #expect(daily.preset == .daily && daily.hour == 6 && daily.minute == 45)
        #expect(try read("0 9 * * 1-5").preset == .weekdays)
        let weekly = try read("0 17 * * 7")
        #expect(weekly.preset == .weekly && weekly.weekday == 0)
        let custom = try read("*/15 * * * *")
        #expect(custom.preset == .custom && custom.cron == "*/15 * * * *")
        #expect(try read("0 9 1 * *").preset == .custom && read("0 9 * * 1,3").preset == .custom && read("61 9 * * *").preset == .custom)
        #expect(try read("0 9 * * 1-5").zone == "UTC")
    }

    @Test func aCustomCronThatIsNotFiveFieldsIsSaidBeforeItIsSent() throws {
        var custom = schedule(.custom)
        custom.cron = "not-a-cron"
        #expect(custom.problem == AgentFormWords.cronFields)
        custom.cron = "0 9 * * * *"
        #expect(custom.problem == AgentFormWords.cronFields)
        var form = AgentFormTests.filled()
        form.add(custom)
        let row = try #require(form.triggers.first)
        #expect(!form.saves && form.triggerProblem(row) == AgentFormWords.cronFields)
    }

    @Test func aCreateSendsWhatItsKindHolds() {
        let made = schedule(.weekly, day: 2).created
        #expect(made.kind == .schedule && made.schedule == "0 9 * * 2" && made.timezone == "America/Chicago" && made.enabled == nil)
        var event = TriggerDraft(kind: .event, zone: "UTC", channel: AgentFormTests.deals)
        event.stage = "in_review"
        let added = event.created
        #expect(added.event == .known(.threadAdded) && added.eventChannelID == AgentFormTests.deals && added.eventStage == nil, "a stage is of task.changed alone")
        event.event = .known(.taskChanged)
        #expect(event.created.eventStage == "in_review" && event.created.schedule == nil)
        var hook = TriggerDraft(kind: .webhook, zone: "UTC", channel: nil)
        hook.enabled = false
        var off = TriggerFields()
        off.kind = .webhook
        off.enabled = false
        #expect(hook.created == off)
    }

    @Test func aChangeSendsOnlyWhatChanged() {
        let old = schedule(.weekly, hour: 17, day: 5)
        var new = old
        #expect(new.changes(from: old).isEmpty)
        new.hour = 18
        new.zone = "UTC"
        new.enabled = false
        let changed = new.changes(from: old)
        #expect(changed.schedule == "0 18 * * 5" && changed.timezone == "UTC" && changed.enabled == false && changed.kind == nil)
        var event = TriggerDraft(kind: .event, zone: "UTC", channel: AgentFormTests.deals)
        event.event = .known(.taskChanged)
        var moved = event
        moved.channelID = AgentFormTests.sales
        moved.stage = "done"
        let fields = moved.changes(from: event)
        #expect(fields.eventChannelID == AgentFormTests.sales && fields.eventStage == "done" && fields.event == nil)
    }

    @Test func aStageTakenOffOrTooLongIsSaidForTheWireCannotClearIt() {
        var event = TriggerDraft(kind: .event, zone: "UTC", channel: AgentFormTests.deals)
        event.event = .known(.taskChanged)
        event.stage = "in_review"
        var cleared = event
        cleared.stage = ""
        #expect(cleared.changeProblem(from: event) == AgentFormWords.stageKept)
        cleared.stage = String(repeating: "s", count: TriggerDraft.longestStage + 1)
        #expect(cleared.problem == AgentFormWords.stageTooLong && cleared.changeProblem(from: event) == AgentFormWords.stageTooLong)
        #expect(event.changeProblem(from: event) == nil)
    }

    @Test func aTriggerOfAKindTheAppDoesNotKnowIsNoDraft() {
        let unknown = RoutineTrigger(id: "t", routineID: "r", kind: .unknown("poll"), createdAt: AgentFormTests.instant, updatedAt: AgentFormTests.instant)
        #expect(TriggerDraft(unknown, zone: "UTC") == nil)
        let form = AgentFormTests.edit(AgentFormTests.held(triggers: [unknown]))
        #expect(form.triggers.isEmpty)
    }

    @Test func aRowSaysItsSentenceAndUnderItWhereWhenOrThatItIsOff() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        calendar.locale = Locale(identifier: "en_GB")
        let now = AgentFormTests.instant
        let names = AgentFormTests.names
        var form = AgentFormTests.edit(AgentFormTests.held(triggers: [
            AgentFormTests.trigger("t1", kind: .event, event: .threadAdded), AgentFormTests.trigger("t2", kind: .webhook, enabled: false),
            AgentFormTests.trigger("t3", kind: .manual),
        ]))
        form.add(schedule(.weekdays))
        let lines = form.triggers.map { AgentFormWords.line($0, channels: names, calendar: calendar, now: now) }
        #expect(lines.map(\.title) == ["A thread is added", "Webhook", "By hand", "Weekdays at 09:00"])
        #expect(lines.map(\.detail) == ["In # deals", "Off", nil, nil])
        var custom = schedule(.custom)
        custom.cron = "*/45 * * * *"
        form.add(custom)
        let said = AgentFormWords.line(try #require(form.triggers.last), channels: names, calendar: calendar, now: now)
        #expect(said.title == "*/45 * * * *")
    }

    @Test func anEventsWordsNameItsStageAsTheBoardDoes() {
        #expect(AgentFormWords.event(.known(.taskChanged), stage: "in_review") == "A task moves to in review")
        #expect(AgentFormWords.event(.known(.taskChanged), stage: "") == "A task changes")
        #expect(AgentFormWords.event(.known(.taskChanged), stage: "parked_for_later") == "A task moves to parked for later")
        #expect(AgentFormWords.event(.unknown("poll"), stage: nil) == "Something happens")
        #expect(AgentFormWords.asks(.known(.askOutbound)) == "Sending outside Sail" && AgentFormWords.asks(.unknown("ask_some")) == "ask_some")
        #expect(AgentFormWords.budget(0, locale: Locale(identifier: "en_US")) == "No limit" && AgentFormWords.budget(2000, locale: Locale(identifier: "en_US")) == "$20.00")
        #expect(AgentFormWords.changed(by: "Ada", fields: []) == "Ada changed this agent.")
        #expect(AgentFormWords.changed(by: nil, fields: ["its name"]) == "Someone changed this agent: its name.")
    }

    @Test func dollarsAreReadAsCentsAndShownToEdit() {
        #expect(AgentValues.cents(of: "20") == 2000 && AgentValues.cents(of: "$1,000") == 100_000 && AgentValues.cents(of: "12.5") == 1250)
        #expect(AgentValues.cents(of: "0.05") == 5 && AgentValues.cents(of: ".5") == 50 && AgentValues.cents(of: "0") == 0)
        #expect(AgentValues.cents(of: "") == nil && AgentValues.cents(of: "1.234") == nil && AgentValues.cents(of: "-5") == nil)
        #expect(AgentValues.cents(of: "1.2.3") == nil && AgentValues.cents(of: "ten") == nil && AgentValues.cents(of: "1000001") == nil)
        #expect(AgentValues.dollars(2000) == "20" && AgentValues.dollars(1250) == "12.50" && AgentValues.dollars(5) == "0.05")
    }
}
