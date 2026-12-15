import Foundation
import SailAPI
import SailDesign
import Testing

/// A pane's divider's arithmetic, a thread's drawers laid across its pane, and what deleting its computer loses, as the sheet says it.
@Suite struct DrawersTests {
    static let span = PaneWidth(least: 200, standard: 236, most: 360)

    /// A drag widens a pane whose divider is at its trailing edge as the pointer moves toward the trailing side and narrows one at
    /// its leading edge, mirrored right to left, measured from where the drag began, in whole points, never past its least or most.
    @Test func aDragFollowsThePointerMirroredAndClamped() {
        let span = Self.span
        #expect(span.dragged(from: 236, by: 40, edge: .trailing, rightToLeft: false) == 276)
        #expect(span.dragged(from: 236, by: -20, edge: .leading, rightToLeft: false) == 256)
        #expect(span.dragged(from: 236, by: 20, edge: .leading, rightToLeft: false) == 216)
        #expect(span.dragged(from: 236, by: -20, edge: .trailing, rightToLeft: true) == 256)
        #expect(span.dragged(from: 236, by: 20, edge: .leading, rightToLeft: true) == 256)
        #expect(span.dragged(from: 236, by: 10.6, edge: .trailing, rightToLeft: false) == 247, "whole points, so the hairline stays crisp")
        for by in stride(from: -600.0, through: 600, by: 0.5) {
            for edge in [PaneWidth.Edge.leading, .trailing] {
                for rightToLeft in [false, true] {
                    let width = span.dragged(from: 236, by: by, edge: edge, rightToLeft: rightToLeft)
                    let grows = (edge == .trailing) == !rightToLeft ? by : -by
                    #expect(width == min(max((236 + grows).rounded(), 200), 360), "\(by) \(edge) \(rightToLeft)")
                    #expect(width == span.dragged(from: 236, by: -by, edge: edge, rightToLeft: !rightToLeft), "right to left mirrors")
                }
            }
        }
    }

    /// A width is kept between the least and the most; a nudge moves it by a step and is kept there too.
    @Test func aWidthIsClampedAndANudgeStepsIt() {
        let span = Self.span
        #expect(span.clamped(10) == 200 && span.clamped(200) == 200 && span.clamped(300) == 300 && span.clamped(360) == 360 && span.clamped(5000) == 360)
        #expect(span.nudged(from: 236, steps: 1) == 236 + DividerMeasure.nudge && span.nudged(from: 236, steps: -1) == 236 - DividerMeasure.nudge)
        #expect(span.nudged(from: 350, steps: 1) == 360 && span.nudged(from: 205, steps: -1) == 200 && span.nudged(from: 236, steps: 0) == 236)
        #expect(DividerMeasure.line == Look.hairline && DividerMeasure.hit == 6)
    }

    /// What the defaults hold for a pane is read back clamped; nothing, or nothing that is a finite number, is its standard; a width
    /// kept is kept clamped, and forgetting it, as a double-click on the divider does, puts the standard back.
    @Test func theRememberedWidthIsReadBackClampedAndForgottenToItsStandard() throws {
        let span = Self.span
        #expect(span.read(nil) == 236 && span.read("wide") == 236 && span.read(Double.nan) == 236 && span.read(Double.infinity) == 236)
        #expect(span.read(300.0) == 300 && span.read(9000.0) == 360 && span.read(12.0) == 200 && span.read(NSNumber(value: 250)) == 250)
        let suite = "DrawersTests.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let remembered = RememberedWidth(key: "pane.width", span: span, defaults: defaults)
        #expect(remembered.width == 236)
        remembered.keep(300)
        #expect(remembered.width == 300 && defaults.double(forKey: "pane.width") == 300)
        remembered.keep(900)
        #expect(remembered.width == 360 && defaults.double(forKey: "pane.width") == 360, "kept clamped")
        defaults.set(5.0, forKey: "pane.width")
        #expect(remembered.width == 200, "a width written elsewhere is read back clamped")
        remembered.forget()
        #expect(remembered.width == 236 && defaults.object(forKey: "pane.width") == nil)
    }

    /// Each drawer's own width: Files a tree's and a file's, Terminal a terminal's, their standards within their spans.
    @Test func eachDrawerDragsWithinItsOwnWidth() {
        #expect(ThreadDrawers.files == PaneWidth(least: 280, standard: 360, most: 720))
        #expect(ThreadDrawers.terminal == PaneWidth(least: 360, standard: 520, most: 1200))
        #expect(ThreadDrawers.conversationLeast == 360 && ThreadDrawers.order == [.files, .terminal])
    }

    /// No drawer open, the conversation takes the whole pane; one open stands at its chosen width at the trailing side while the
    /// conversation keeps its least, shrinking to its least before it stands in the conversation's place.
    @Test func oneDrawerStandsBesideTheConversationThenInItsPlace() {
        #expect(ThreadDrawers.laid(width: 900, open: []) == ThreadLaid(conversation: 900, drawers: []))
        #expect(ThreadDrawers.laid(width: 900, open: [.conversation]) == ThreadLaid(conversation: 900, drawers: []))
        #expect(ThreadDrawers.laid(width: 1200, open: [.terminal]) == ThreadLaid(conversation: 680, drawers: [.init(.terminal, 520)]))
        #expect(ThreadDrawers.laid(width: 1200, open: [.terminal], chosen: [.terminal: 700]) == ThreadLaid(conversation: 500, drawers: [.init(.terminal, 700)]))
        #expect(ThreadDrawers.laid(width: 1200, open: [.terminal], chosen: [.terminal: 5000]) == ThreadLaid(conversation: 360, drawers: [.init(.terminal, 840)]))
        #expect(ThreadDrawers.laid(width: 800, open: [.terminal]) == ThreadLaid(conversation: 360, drawers: [.init(.terminal, 440)]), "it shrinks first")
        #expect(ThreadDrawers.laid(width: 720, open: [.terminal]) == ThreadLaid(conversation: 360, drawers: [.init(.terminal, 360)]))
        #expect(ThreadDrawers.laid(width: 719, open: [.terminal]) == ThreadLaid(conversation: 0, drawers: [.init(.terminal, 719)], inPlace: .terminal))
        #expect(ThreadDrawers.laid(width: 640, open: [.files]) == ThreadLaid(conversation: 360, drawers: [.init(.files, 280)]))
        #expect(ThreadDrawers.laid(width: 639, open: [.files]) == ThreadLaid(conversation: 0, drawers: [.init(.files, 639)], inPlace: .files))
    }

    /// Both open stand Files nearer the conversation and Terminal at the far edge, whichever was opened first; narrower, the one
    /// opened first gives way first, then the other, down to their leasts; then the one opened last stands beside the conversation
    /// alone, the other set aside; then in its place.
    @Test func bothDrawersGiveWayInTurnThenTheLastOpenedStandsAloneThenInPlace() {
        for open: [ThreadPart] in [[.files, .terminal], [.terminal, .files]] {
            #expect(ThreadDrawers.laid(width: 1600, open: open).drawers == [.init(.files, 360), .init(.terminal, 520)], "\(open)")
            #expect(ThreadDrawers.laid(width: 1600, open: open).conversation == 720)
        }
        #expect(ThreadDrawers.laid(width: 1200, open: [.files, .terminal]) == ThreadLaid(conversation: 360, drawers: [.init(.files, 320), .init(.terminal, 520)]))
        #expect(ThreadDrawers.laid(width: 1200, open: [.terminal, .files]) == ThreadLaid(conversation: 360, drawers: [.init(.files, 360), .init(.terminal, 480)]))
        #expect(ThreadDrawers.laid(width: 1000, open: [.files, .terminal]) == ThreadLaid(conversation: 360, drawers: [.init(.files, 280), .init(.terminal, 360)]))
        #expect(ThreadDrawers.laid(width: 999, open: [.files, .terminal]) == ThreadLaid(conversation: 479, drawers: [.init(.terminal, 520)]), "Files set aside")
        #expect(ThreadDrawers.laid(width: 999, open: [.terminal, .files]) == ThreadLaid(conversation: 639, drawers: [.init(.files, 360)]), "Terminal set aside")
        #expect(ThreadDrawers.laid(width: 700, open: [.terminal, .files]) == ThreadLaid(conversation: 360, drawers: [.init(.files, 340)]))
        #expect(ThreadDrawers.laid(width: 639, open: [.terminal, .files]) == ThreadLaid(conversation: 0, drawers: [.init(.files, 639)], inPlace: .files))
        #expect(ThreadDrawers.laid(width: 719, open: [.files, .terminal]) == ThreadLaid(conversation: 0, drawers: [.init(.terminal, 719)], inPlace: .terminal))
    }

    /// At every width from nothing to a wide screen, for every set of drawers open in every order and every choice of widths: the
    /// pane is filled exactly; the conversation never stands under its least beside a drawer; each drawer shown stands within its
    /// own width but the one in the conversation's place, which fills the pane; the one opened last always shows; Files stand
    /// nearer the conversation; and the threads' wants are exactly the room the drawers stand beside the conversation in.
    @Test func everyWidthIsFilledAndTheConversationKeepsItsLeast() {
        let opens: [[ThreadPart]] = [[], [.files], [.terminal], [.files, .terminal], [.terminal, .files]]
        let choices: [[ThreadPart: Double]] = [[:], [.files: 0, .terminal: 0], [.files: 720, .terminal: 1200], [.files: 500, .terminal: 400]]
        for open in opens {
            for chosen in choices {
                for width in stride(from: 0.0, through: 2600, by: 1) {
                    let laid = ThreadDrawers.laid(width: width, open: open, chosen: chosen), said = "\(open) \(chosen) \(width)"
                    #expect(laid.conversation + laid.drawers.map(\.width).reduce(0, +) == width, "\(said)")
                    #expect(laid.drawers.map(\.part) == ThreadDrawers.order.filter { laid.shows($0) }, "\(said)")
                    guard let last = open.last else {
                        #expect(laid == ThreadLaid(conversation: width, drawers: []), "\(said)")
                        continue
                    }
                    #expect(laid.shows(last), "\(said)")
                    if let inPlace = laid.inPlace {
                        #expect(inPlace == last && laid.conversation == 0 && laid.drawers == [.init(last, width)], "\(said)")
                        #expect(ThreadDrawers.wants(open).allSatisfy { $0 > width }, "\(said)")
                    } else {
                        #expect(laid.conversation >= ThreadDrawers.conversationLeast, "\(said)")
                        for drawer in laid.drawers {
                            let span = drawer.part.drawer
                            #expect(span.map { drawer.width >= $0.least && drawer.width <= $0.most } == true, "\(said)")
                        }
                        let wants = ThreadDrawers.wants(open)
                        #expect(laid.drawers.count == open.count ? wants[0] <= width : wants.first! > width && wants.last! <= width, "\(said)")
                    }
                }
            }
        }
        #expect(ThreadDrawers.wants([]) == [] && ThreadDrawers.wants([.files]) == [640] && ThreadDrawers.wants([.terminal]) == [720])
        #expect(ThreadDrawers.wants([.files, .terminal]) == [1000, 720] && ThreadDrawers.wants([.terminal, .files]) == [1000, 640])
    }

    /// Where each drawer stands from the pane's leading edge, from the conversation outward.
    @Test func eachDrawerStandsAfterTheOnesBeforeIt() throws {
        let laid = ThreadDrawers.laid(width: 1600, open: [.terminal, .files])
        let files = try #require(laid.span(of: .files)), terminal = try #require(laid.span(of: .terminal))
        #expect(files.start == 720 && files.width == 360 && terminal.start == 1080 && terminal.width == 520)
        #expect(laid.span(of: .conversation) == nil && ThreadDrawers.laid(width: 999, open: [.terminal, .files]).span(of: .terminal) == nil)
    }

    static let stopped = ChannelThread.Computer(kind: .known(.workspace), state: .known(.stopped))

    static func holdings(_ repositories: [ComputerHoldings.Repository], shared: Bool = false, unread: String? = nil) -> ComputerHoldings {
        ComputerHoldings(threadID: "t", computer: stopped, shared: shared, repositories: repositories, unread: unread, confirm: "word")
    }

    /// What deleting the computer loses, line by line: each repository's path, each kind of work it holds counted with its first
    /// names under it and the rest counted, in the order uncommitted, untracked, stashes, unpushed; a missing repository; and what Sail
    /// cannot see, always last.
    @Test func whatADeleteLosesIsSaidRepositoryByRepository() {
        let loss = ComputerLoss(Self.holdings([
            .init(
                path: "workspace/app", uncommitted: .init(shown: ["src/a.ts", "src/b.ts"], count: 5), untracked: .init(shown: ["notes.md"], count: 1),
                stashes: .init(shown: ["stash@{0}: WIP on main: 1c2d3e4 Try"], count: 1), unpushed: .init(shown: ["4f2a9c1 Retry"], count: 3)
            ),
            .init(path: "workspace/docs", missing: true),
            .init(path: ".", unpushed: .init(shown: [], count: 2)),
        ]))
        #expect(loss.lines == [
            .loses, .repository("workspace/app"), .kind(.uncommitted, count: 5), .named("src/a.ts"), .named("src/b.ts"), .more(3), .kind(.untracked, count: 1), .named("notes.md"),
            .kind(.stashes, count: 1), .named("stash@{0}: WIP on main: 1c2d3e4 Try"), .kind(.unpushed, count: 3), .named("4f2a9c1 Retry"), .more(2),
            .missing("workspace/docs"), .repository("."), .kind(.unpushed, count: 2), .more(2), .notSeen,
        ])
        #expect(loss.lines.map(\.said) == [
            "Deleting it loses this work:", "workspace/app", "5 uncommitted changes", "src/a.ts", "src/b.ts", "and 3 more", "1 untracked file", "notes.md", "1 stash",
            "stash@{0}: WIP on main: 1c2d3e4 Try", "3 unpushed commits", "4f2a9c1 Retry", "and 2 more", "workspace/docs is not in it.", ".", "2 unpushed commits",
            "and 2 more", ComputerWords.notSeen,
        ])
    }

    /// Each kind counted in the singular for one and the plural for more.
    @Test func eachKindIsCountedInItsOwnWords() {
        #expect(ComputerLoss.Kind.allCases.map { ComputerWords.counted($0, 1) } == ["1 uncommitted change", "1 untracked file", "1 stash", "1 unpushed commit"])
        #expect(ComputerLoss.Kind.allCases.map { ComputerWords.counted($0, 2) } == ["2 uncommitted changes", "2 untracked files", "2 stashes", "2 unpushed commits"])
    }

    /// Nothing found says so; a look made but not inside the computer says why and that a delete may lose work, whatever its
    /// repositories; a shared computer says first that the owner's other threads lose it too.
    @Test func nothingFoundUnreadAndSharedAreSaid() {
        #expect(ComputerLoss(Self.holdings([])).lines == [.nothing, .notSeen])
        #expect(ComputerLoss(Self.holdings([], unread: "Incus did not answer")).lines == [.unread("Incus did not answer"), .notSeen])
        #expect(ComputerLoss(Self.holdings([.init(path: "a", missing: true)], unread: "no git")).lines == [.unread("no git"), .notSeen])
        #expect(ComputerLoss(Self.holdings([], shared: true)).lines == [.shared, .nothing, .notSeen])
        #expect(ComputerLoss(Self.holdings([.init(path: "a", untracked: .init(shown: ["x"], count: 1))], shared: true)).lines == [.shared, .loses, .repository("a"), .kind(.untracked, count: 1), .named("x"), .notSeen])
        #expect(ComputerLoss.Line.unread("Incus did not answer").said == "Sail could not look inside it (Incus did not answer), so deleting it may lose work.")
        #expect(ComputerLoss.Line.shared.said == "Your other threads that use this computer lose it too.")
        #expect(ComputerLoss.Line.nothing.said == ComputerWords.nothing && ComputerWords.lookFailed("Busy.") == "Sail could not look at what it holds. Busy.")
    }
}
