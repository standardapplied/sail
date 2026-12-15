import Foundation

/// A template's build as a channel's Environment says it: the groups of its steps, each done, running, failed or to come; why it
/// failed and what Build Again keeps; and its times.
public enum TemplateBuild {
    /// A group's mark: done (a check), running (the spinner), failed (a cross), or to come (a hollow dot).
    public enum Mark: Equatable, Sendable {
    case done, running, failed, coming
    }

    public struct Group: Equatable, Sendable {
    public let name: String
    public let mark: Mark

    public init(name: String, mark: Mark) {
        self.name = name
        self.mark = mark
    }
    }

    /// Why a build failed and what to do, a line each, in the server's words: its remedy's first
    /// command as who acts, or its words where it names none.
    public static func reason(_ reason: String?, remedy: [RemedyPart]?) -> [String] {
        let words = (remedy ?? []).compactMap { part -> String? in if case let .words(text) = part { text } else { nil } }.joined()
        return [reason, Said.fix(remedy ?? [], otherwise: words.isEmpty ? nil : words)].compactMap { $0 }
    }

    /// Who may build a template, as a person without `build` is told.
    public static let askABuilder = "Ask an admin to build it again."

    /// What Build Again keeps of a build stopped at `step` of `steps`: the server resumes at the
    /// step that did not finish, unless every step before the last had (a failure at the last
    /// step), when it runs them all again (`TemplateBuild.tracker`).
    public static func picksUp(at step: Int, of steps: Int) -> String {
        switch step {
        case 1, steps: "Build again runs every step again."
        case 2: "Build again picks up at step 2; the step before it is kept."
        default: "Build again picks up at step \(step); the \(step - 1) before it are kept."
        }
    }

    /// The groups of a channel's template's build as the server tells them (`groups`, each from its first step to the step
    /// before the next one's, the last to `steps`), in the kit's words, marked as ``marks(_:at:failed:)`` marks its own: a
    /// group this app does not know is part of the one before it.
    public static func marks(groups: [ChannelEnvironment.Template.Build.Group], of steps: Int, at step: Int, failed: Bool) -> [Group] {
        var spans: [(name: String, last: Int)] = []
        for group in groups {
            guard case let .known(name) = group.name else { continue }
            if !spans.isEmpty { spans[spans.count - 1].last = group.firstStep - 1 }
            spans.append((name.words, steps))
        }
        return marks(spans, at: step, failed: failed)
    }

    /// Each of `spans`, which runs from the step after the one before it to its `last`, done, running (failed, when `failed`)
    /// or to come by the step `step` the build is on.
    private static func marks(_ spans: [(name: String, last: Int)], at step: Int, failed: Bool) -> [Group] {
        spans.indices.map { index -> Group in
            let first = index == 0 ? 1 : spans[index - 1].last + 1, last = spans[index].last
            let mark: Mark = last < step ? .done : first > step ? .coming : failed ? .failed : .running
            return Group(name: spans[index].name, mark: mark)
        }
    }

    /// The time `date` was at, as a person reads a clock where they are ("14:02").
    public static func clock(_ date: Date, _ timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }

    /// The time between `start` and `end` as the card's corner says it: "4:18", "1:04:18".
    public static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = max(Int(end.timeIntervalSince(start)), 0), hours = seconds / 3600, minutes = seconds % 3600 / 60
        let rest = String(format: "%02d", seconds % 60)
        return hours > 0 ? "\(hours):" + String(format: "%02d", minutes) + ":\(rest)" : "\(minutes):\(rest)"
    }
}
