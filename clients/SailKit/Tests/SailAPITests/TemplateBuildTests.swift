import SailAPI
import Testing

/// A channel's template's build as its Environment says it: its groups marked by the step the build is on, and what Build Again
/// keeps.
@Suite struct TemplateBuildTests {
    static let told: [ChannelEnvironment.Template.Build.Group] = zip(BuildGroupName.allCases, [1, 5, 10, 11, 13, 15, 17]).map { .init(name: .known($0), firstStep: $1) }

    /// A channel's template's build is drawn by the groups the server tells, in the kit's words, each from its first step to the
    /// step before the next one's and the last to the build's last: done, running or to come by the step the build is on, every
    /// one done once the build is past its last step, and the one it stopped in failed.
    @Test(arguments: [(1, 0), (4, 0), (5, 1), (9, 1), (10, 2), (11, 3), (12, 3), (13, 4), (14, 4), (15, 5), (16, 5), (17, 6), (18, 6), (19, 7)])
    func theServersGroupsAreMarkedByTheStepTheBuildIsOn(_ step: Int, _ running: Int) {
        let groups = TemplateBuild.marks(groups: Self.told, of: 18, at: step, failed: false)
        let names = ["Container created", "Tools installed", "Runtimes installed", "Repositories cloned", "Services set up", "Agents installed", "Ready for workspaces"]
        #expect(groups.map(\.name) == names)
        #expect(groups.map(\.mark) == (0 ..< 7).map { $0 < running ? .done : $0 == running ? .running : .coming }, "step \(step)")
        let stopped = TemplateBuild.marks(groups: Self.told, of: 18, at: step, failed: true)
        #expect(stopped.map(\.mark) == (0 ..< 7).map { $0 < running ? .done : $0 == running ? .failed : .coming }, "stopped at step \(step)")
    }

    /// A group this app does not know is part of the one before it, and one before the first it knows part of that first: the
    /// groups it draws stay the ones it has words for, and none is found by its position.
    @Test func aGroupTheAppDoesNotKnowIsPartOfTheOneBeforeIt() {
        var groups = Self.told.map { ChannelEnvironment.Template.Build.Group(name: $0.name, firstStep: $0.firstStep + 2) }
        groups.insert(.init(name: .unknown("images_pulled"), firstStep: 1), at: 0)
        groups.insert(.init(name: .unknown("drivers_installed"), firstStep: 9), at: 3)
        let marks = { (step: Int) in TemplateBuild.marks(groups: groups, of: 20, at: step, failed: false).map(\.mark) }
        #expect(marks(1) == [.running, .coming, .coming, .coming, .coming, .coming, .coming], "a step before the first group known is the first's")
        #expect(marks(9) == [.done, .running, .coming, .coming, .coming, .coming, .coming], "step 9 is still among the tools")
        #expect(marks(12) == [.done, .done, .running, .coming, .coming, .coming, .coming])
        #expect(TemplateBuild.marks(groups: [], of: 18, at: 3, failed: false).isEmpty)
    }
    /// What Build Again keeps of a build stopped at a step, as any card of a build says it (``TemplateBuild/picksUp(at:of:)``):
    /// every step again from the first or the last, the one step before the second, the count before any other.
    @Test func whatBuildAgainKeepsIsSaidByTheStepItStoppedAt() {
        let said = [1, 2, 3, 17, 18].map { TemplateBuild.picksUp(at: $0, of: 18) }
        #expect(said == [
            "Build again runs every step again.", "Build again picks up at step 2; the step before it is kept.",
            "Build again picks up at step 3; the 2 before it are kept.", "Build again picks up at step 17; the 16 before it are kept.",
            "Build again runs every step again.",
        ])
        #expect(TemplateBuild.picksUp(at: 2, of: 2) == "Build again runs every step again.")
    }
}
