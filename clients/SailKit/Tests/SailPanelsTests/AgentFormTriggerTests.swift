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

    private let english = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")

    @Test func dollarsAreReadInThePersonsLocale() {
        #expect(AgentValues.cents(of: "20", locale: english) == 2000 && AgentValues.cents(of: "$1,000", locale: english) == 100_000)
        #expect(AgentValues.cents(of: "12.5", locale: english) == 1250 && AgentValues.cents(of: "1,000.50", locale: english) == 100_050)
        #expect(AgentValues.cents(of: "0.05", locale: english) == 5 && AgentValues.cents(of: ".5", locale: english) == 50 && AgentValues.cents(of: "0", locale: english) == 0)
        #expect(AgentValues.cents(of: "12,50", locale: german) == 1250, "a comma-decimal phone's 12,50 is twelve fifty, not 1,250")
        #expect(AgentValues.cents(of: "1.000,50", locale: german) == 100_050 && AgentValues.cents(of: "1.234", locale: german) == 123_400)
        #expect(AgentValues.dollars(2000, locale: english) == "20" && AgentValues.dollars(1250, locale: english) == "12.50")
        #expect(AgentValues.dollars(1250, locale: german) == "12,50" && AgentValues.dollars(5, locale: english) == "0.05")
    }

    @Test func whatIsNoPlainAmountIsRefusedNeverZero() {
        for typed in ["", ".", "-5", "1.234", "1.2.3", "ten", "12,50", "1,00", "1000001", "99999999999999999999", "1,000,0000"] {
            #expect(AgentValues.cents(of: typed, locale: english) == nil, "\(typed)")
        }
        #expect(AgentValues.cents(of: "1000000", locale: english) == AgentValues.mostCents, "the server's most is taken")
        #expect(AgentValues.cents(of: "12.50", locale: german) == nil && AgentValues.cents(of: ",", locale: german) == nil)
    }

    @Test func aSpendADayOfNothingIsRefusedAndNoLimitIsOnlyTheEmptyField() {
        #expect(AgentValues.daily("", locale: english) == .empty && AgentValues.daily("20", locale: english) == .cents(2000))
        #expect(AgentValues.daily("0", locale: english) == .refused(AgentFormWords.zeroDaily) && AgentValues.daily("0.00", locale: english).problem == AgentFormWords.zeroDaily)
        #expect(AgentValues.daily("1.", locale: english) == .cents(100) && AgentValues.daily("x", locale: english).problem == AgentFormWords.notAnAmount)
        #expect(AgentValues.perRun("", locale: english, held: nil) == .empty && AgentValues.perRun("", locale: english, held: 400).problem == AgentFormWords.runKept)
        #expect(AgentValues.perRun("0", locale: english, held: nil).problem == AgentFormWords.zeroRun && AgentValues.perRun("4", locale: english, held: 400) == .cents(400))
        #expect(AgentValues.perRun("4,5", locale: english, held: nil).problem == AgentFormWords.notAnAmount && AmountTyped.empty.problem == nil)
    }

    @Test func aTimeOfDayIsTheDraftsHourAndMinuteWhateverTheZone() {
        for hour in 0 ..< 24 {
            for minute in stride(from: 0, to: 60, by: 1) {
                let shown = WallClock.time(of: WallClock.date(hour: hour, minute: minute))
                #expect(shown.hour == hour && shown.minute == minute)
            }
        }
        var chicago = Calendar(identifier: .gregorian)
        chicago.timeZone = TimeZone(identifier: "America/Chicago") ?? .gmt
        let spring = chicago.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 2, minute: 30))
        #expect(spring.map { chicago.component(.hour, from: $0) } == 3, "on a DST start day 2:30 is no time in Chicago")
        let picked = WallClock.time(of: WallClock.date(hour: 2, minute: 30))
        #expect(picked.hour == 2 && picked.minute == 30, "the picker's clock keeps no daylight saving, so 2:30 is 2:30")
        #expect(WallClock.zone.secondsFromGMT() == 0 && WallClock.calendar.timeZone == WallClock.zone)
    }

    @Test func aZoneThePhoneCannotReadIsKeptAsItIsAndSentUnchanged() throws {
        var draft = try #require(TriggerDraft(RoutineTrigger(
            id: "t", routineID: "r", kind: .known(.schedule), scheduleCron: "0 9 * * 1-5", timezone: "Mars/Olympus", createdAt: AgentFormTests.instant,
            updatedAt: AgentFormTests.instant
        ), zone: "America/Chicago"))
        let old = draft
        #expect(draft.zone == "Mars/Olympus" && draft.hour == 9)
        let later = WallClock.time(of: WallClock.date(hour: 10, minute: 15))
        (draft.hour, draft.minute) = (later.hour, later.minute)
        let changed = draft.changes(from: old)
        #expect(changed.schedule == "15 10 * * 1-5" && changed.timezone == nil, "the zone is not touched unless the person picks another")
        #expect(draft.created.timezone == "Mars/Olympus")
    }

    @Test func anEventWithNoChannelIsItsHomeChannels() throws {
        var event = TriggerDraft(kind: .event, zone: "UTC", channel: nil)
        event.event = .known(.threadAdded)
        let form = AgentFormTests.edit()
        let row = AgentTriggerRow(id: "t", origin: .rule("t"), saved: event, draft: event)
        #expect(form.line(row, calendar: Calendar(identifier: .gregorian), now: AgentFormTests.instant).detail == "In # deals")
        #expect(event.problem == nil && event.created.eventChannelID == nil, "none named, the server takes its home")
    }
}
