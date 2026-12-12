import SailMeasures
import Testing

/// The drive's verdict on a step's budgets: a clock's budget missed fails the step where timing is
/// gated and is only said where it is not; what must hold on any machine fails it in both.
@Suite struct BudgetsTests {
    static let echo = "echo key to echo p95 <= 50 ms (net 128.3 ms)"
    static let dropped = "every echo measured"

    @Test func aStepThatMissedNothingIsWithinEveryBudgetWhetherGatedOrNot() {
        for gated in [true, false] {
            let verdict = Budgets.judge(missed: [], late: [], gated: gated)
            #expect(verdict.ok && verdict.said == "within every budget", "\(verdict)")
        }
        #expect(Budgets.judge(missed: [], late: [], gated: true, within: "within every ceiling").said == "within every ceiling")
    }

    @Test func aBudgetOfTheClockMissedFailsTheStepWhenGatedAndIsOnlySaidWhenNot() {
        let gated = Budgets.judge(missed: [], late: [Self.echo], gated: true)
        #expect(!gated.ok && gated.said == "missed: \(Self.echo)", "\(gated)")
        let reported = Budgets.judge(missed: [], late: [Self.echo], gated: false)
        #expect(reported.ok && reported.said == "wall-clock budgets missed, reported and not gated on this run: \(Self.echo)", "\(reported)")
    }

    @Test func aBudgetThatMustHoldOnAnyMachineFailsTheStepWhetherGatedOrNot() {
        let gated = Budgets.judge(missed: [Self.dropped], late: [Self.echo], gated: true)
        #expect(!gated.ok && gated.said == "missed: \(Self.dropped); \(Self.echo)", "\(gated)")
        let reported = Budgets.judge(missed: [Self.dropped], late: [Self.echo], gated: false)
        #expect(!reported.ok && reported.said == "missed: \(Self.dropped); wall-clock budgets missed, reported and not gated on this run: \(Self.echo)", "\(reported)")
        #expect(!Budgets.judge(missed: [Self.dropped], late: [], gated: false).ok)
    }
}
