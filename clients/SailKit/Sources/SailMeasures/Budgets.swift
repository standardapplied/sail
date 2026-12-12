/// A drive step's verdict on its budgets, which are of two kinds: what must hold on any machine
/// (an echo received, no key dropped, a flood shown to its last bytes), and what a clock says
/// (a latency, a hold, a wait). On a shared runner nothing passes or fails on the machine's speed:
/// there the clock's budgets are said when missed and not gated; the rest gates as ever.
public enum Budgets {
    /// `missed` the budgets of the first kind that were not met and `late` those of the second,
    /// each named; `gated` whether a late one fails the step. The step's words name every miss,
    /// and say which were not gated; `within` is what they say of a step that missed none.
    public static func judge(missed: [String], late: [String], gated: Bool, within: String = "within every budget") -> (ok: Bool, said: String) {
        let failed = gated ? missed + late : missed
        var said: [String] = []
        if !failed.isEmpty { said.append("missed: \(failed.joined(separator: "; "))") }
        if !gated, !late.isEmpty { said.append("wall-clock budgets missed, reported and not gated on this run: \(late.joined(separator: "; "))") }
        return (failed.isEmpty, said.isEmpty ? within : said.joined(separator: "; "))
    }
}
