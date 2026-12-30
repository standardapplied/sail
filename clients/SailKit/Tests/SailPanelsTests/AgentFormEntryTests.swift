import Foundation
import SailAPI
@testable import SailPanels
import Testing

/// What an agent's edit page decides the same way on the Mac and the phone: what runs it, how a budget and a time of day read as
/// typed, what a trigger being entered may become, and how a channel is said.
@Suite struct AgentFormEntryTests {
    @Test func whatRunsAnAgentIsACodingAgentOrHelios() {
        var values = AgentValues(channel: nil, agent: "claude-code")
        #expect(values.engine == .harness("claude-code"))
        values.engine = .helios
        #expect(values.runtime == .known(.helios) && values.agent == "claude-code" && values.engine == .helios)
        values.engine = .harness("codex")
        #expect(values.runtime == .known(.harness) && values.agent == "codex")
        values.engine = nil
        #expect(values.engine == .harness("codex"), "none chosen changes nothing")
        values.runtime = .unknown("wasm")
        #expect(values.engine == nil)
        #expect(AgentValues().engine == nil, "a coding agent not chosen yet is none")
        for engine in [AgentEngine.helios, .harness("claude-code"), .harness("helios-next")] {
            #expect(AgentEngine(id: engine.id) == engine)
        }
    }

    @Test func aBudgetShowsAsItIsTypedAndEmptyForNone() {
        var values = AgentValues()
        let english = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")
        #expect(values.dailyTyped(locale: english).isEmpty && values.runTyped(locale: english).isEmpty)
        values.dailyBudgetCents = 2000
        values.budgetCents = 1250
        #expect(values.dailyTyped(locale: english) == "20" && values.runTyped(locale: english) == "12.50" && values.runTyped(locale: german) == "12,50")
        values.budgetCents = 0
        #expect(values.runTyped(locale: english) == "0", "a run's budget of nothing is still one the server holds")
    }

    @Test func aTimeOfDayIsReadAsTypedOrNotAtAll() throws {
        let read = { (typed: String) in WallClock.read(typed).map { [$0.hour, $0.minute] } }
        #expect(read("9:00") == [9, 0] && read("09:05") == [9, 5] && read(" 17:30 ") == [17, 30] && read("0:00") == [0, 0] && read("23:59") == [23, 59])
        #expect(read("7") == [7, 0] && read("5:30 pm") == [17, 30] && read("12am") == [0, 0] && read("12:15 PM") == [12, 15] && read("9am") == [9, 0])
        for typed in ["", "24:00", "9:60", "9:5", "9:005", "-1:00", "+9:00", "9.30", "nine", "13pm", "0am", "9:30:00", ":30", "9:", "１２:00"] {
            #expect(read(typed) == nil, "\(typed) is no time of day")
        }
        for (hour, minute) in [(0, 0), (9, 5), (17, 30), (23, 59)] {
            let typed = WallClock.typed(hour: hour, minute: minute)
            #expect(read(typed) == [hour, minute])
        }
        #expect(WallClock.typed(hour: 9, minute: 5) == "9:05")
    }

    @Test func aNewTriggerSwitchesKindKeepingItsZoneAndTakingTheHomeChannel() {
        let schedule = TriggerDraft(kind: .schedule, zone: "America/Chicago", channel: nil)
        let event = schedule.switched(to: .event, home: "home")
        #expect(event.kind == .event && event.zone == "America/Chicago" && event.channelID == "home")
        var elsewhere = event
        elsewhere.channelID = "other"
        #expect(elsewhere.switched(to: .webhook, home: "home").channelID == "other")
        var typed = schedule
        typed.cron = "1 2 3 4 5"
        #expect(typed.switched(to: .schedule, home: "home") == typed, "the same kind keeps what was entered")
        #expect(TriggerDraft.kinds == [.schedule, .event, .webhook, .manual])
    }

    @Test func aTriggerBeingEnteredSaysWhatIsWrongOnlyOnceSomethingIsTyped() {
        var cron = TriggerDraft(kind: .schedule, zone: "UTC", channel: nil)
        cron.preset = .custom
        #expect(cron.entryProblem(from: nil) == nil && cron.blocked(from: nil), "a cron not typed yet is not said, and not taken")
        cron.cron = "0 9 *"
        #expect(cron.entryProblem(from: nil) == AgentFormWords.cronFields && cron.blocked(from: nil))
        cron.cron = "0 9 * * 1"
        #expect(cron.entryProblem(from: nil) == nil && !cron.blocked(from: nil))
        var staged = TriggerDraft(kind: .event, zone: "UTC", channel: "c")
        staged.event = .known(.taskChanged)
        staged.stage = "in_review"
        var cleared = staged
        cleared.stage = ""
        #expect(cleared.entryProblem(from: staged) == AgentFormWords.stageKept && cleared.blocked(from: staged))
        #expect(cleared.entryProblem(from: nil) == nil && !cleared.blocked(from: nil), "one the server does not hold has no stage to keep")
    }

    @Test func aChannelIsSaidByItsNameOrAsOneThePersonIsNotIn() {
        let form = AgentForm(writes: true, channel: "c1", agent: nil, zone: "UTC", channels: ["c1": "deals"])
        #expect(form.channelSaid("c1") == "# deals" && form.channelSaid("c9") == AgentFormWords.notMember && form.channelSaid(nil) == nil)
        #expect(AgentFormWords.heard(in: "c1", of: form) == "# deals" && AgentFormWords.heard(in: nil, of: form) == AgentFormWords.homeChannel)
        #expect(AgentFormWords.heard(in: "c1", of: nil) == AgentFormWords.notMember, "a channel named while the form is not read is not the home channel")
        #expect(AgentFormWords.heard(in: nil, of: nil) == AgentFormWords.homeChannel)
        #expect(AgentFormWords.stages.first?.value == "" && AgentFormWords.stages.count > 1 && AgentFormWords.weekdays.count == 7)
        #expect(AgentFormWords.on(.schedule) == "Schedule on" && AgentFormWords.editing("Deal Desk") == "Edit Deal Desk" && AgentFormWords.editing("") == "Edit")
    }
}
