import AppKit
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// A channel's Environment shows its template's build (`buildCard` of the first-impressions page, section 6): the card is laid
/// out whole narrower than the Environment's column at the least window and wide, mirrored right to left; Build Again is offered
/// only to those who may build; the shell tells the card when its window goes off screen and comes back.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct BuildCardViewTests {
    init() {
        ExitWatch.install()
    }

    static let long = "acme-payments-reconciliation-service"
    /// Narrower than the Environment's column at the least window, the threads' least and the thread's less the page's padding.
    static let least = 380.0
    static let groups = [
        BuildCardShows.Group("Fetch the base image and the toolchains it names", .done), BuildCardShows.Group("Install the project's dependencies", .running),
        BuildCardShows.Group("Run the template's checks", .coming),
    ]

    /// A build of the long project's template running at step 10 of 18.
    static let building = BuildCardShows(
        stage: .building, title: "Building \(long)’s template", started: "Started by you at 09:41", startedAt: Date(timeIntervalSince1970: 0), done: 10.0 / 18,
        at: "step 10 of 18", groups: groups, foot: "The build keeps going if you leave this page or close Sail."
    )

    /// The same build stopped at step 11, its reason the server's long sentences; Build Again offered (`builds`) with what it keeps,
    /// and a refusal of it said under it, or, for someone who may not build, who to ask.
    static func failed(builds: Bool = true, refused: Bool = false) -> BuildCardShows {
        BuildCardShows(
            stage: .failed, title: "\(long)’s template did not finish", started: "Started by dana at 09:41", startedAt: Date(timeIntervalSince1970: 0),
            endedAt: Date(timeIntervalSince1970: 300), done: 11.0 / 18, at: "stopped at step 11 of 18",
            groups: [BuildCardShows.Group(groups[0].name, .done), BuildCardShows.Group(groups[1].name, .failed), BuildCardShows.Group(groups[2].name, .coming)],
            reason: TemplateBuild.reason("The step that installs the project's dependencies exited with status 1 after the package registry refused the connection.", remedy: nil),
            buildsAgain: builds, refusal: refused ? ["This control plane is read-only while it is being upgraded. Try again once it is done."] : [],
            foot: builds ? TemplateBuild.picksUp(at: 11, of: 18) : TemplateBuild.askABuilder
        )
    }

    static func shown(_ build: BuildCardShows, width: Double, direction: NSUserInterfaceLayoutDirection = .leftToRight) throws -> BuildCard {
        let card = BuildCard(look: .light, titleFont: try TitleFont(directory: LookTests.fonts), mono: try LabelFont(directory: LookTests.fonts))
        card.userInterfaceLayoutDirection = direction
        card.show(build)
        card.frame = NSRect(x: 0, y: 0, width: width, height: card.height(width: width))
        card.layout()
        return card
    }

    /// Every line of the card is whole at the least window and wide, a long project's name and the
    /// server's long sentences included: each wraps within its own place, none runs past the card's
    /// sides or into another, and the card is as tall as all of them.
    @Test(arguments: [false, true])
    func theCardIsLaidOutWhole(_ wide: Bool) throws {
        let width = wide ? 600 : Self.least
        let builds = [Self.building, Self.failed(refused: true), Self.failed(builds: false)]
        for build in builds {
            for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
                let card = try Self.shown(build, width: width, direction: direction)
                let laid = card.laid(width: width, now: Date(timeIntervalSince1970: 0))
                let boxes = laid.texts.map { $0.rect } + [laid.again].compactMap { $0 }
                for (text, rect) in laid.texts {
                    #expect(rect.minX >= BuildCard.padding - 0.5 && rect.maxX <= width - BuildCard.padding + 0.5, "'\(text.string)' at \(rect) in \(width)")
                    #expect(BuildCard.height(text, Double(rect.width)) <= Double(rect.height) + 0.5, "'\(text.string)' cut in \(rect)")
                    #expect(Double(rect.maxY) + BuildCard.compact.padding <= laid.height + 0.5, "'\(text.string)' below the card")
                }
                for (index, one) in boxes.enumerated() {
                    for other in boxes[(index + 1)...] {
                        #expect(!one.insetBy(dx: 0.5, dy: 0.5).intersects(other.insetBy(dx: 0.5, dy: 0.5)), "\(one) over \(other) at \(width): \(build.title)")
                    }
                }
                if build.buildsAgain {
                    #expect(!card.again.isHidden && card.bounds.contains(card.again.frame), "Build Again at \(card.again.frame) outside \(card.bounds)")
                }
            }
        }
    }

    /// Right to left, the card is mirrored: the mark, the running group's spinner and Build Again
    /// stand at the trailing side, each where the left-to-right card has it, measured from the other
    /// edge; so does every part it draws (each text, the bar and its fill, which runs from the right,
    /// the groups' icons, the tinted box and the refusal's mark).
    @Test func theCardIsMirroredRightToLeft() throws {
        let width = 600.0, now = Date(timeIntervalSince1970: 0)
        let mirror = { (rect: NSRect) in NSRect(x: width - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height)) }
        for build in [Self.building, Self.failed(), Self.failed(refused: true)] {
            let ltr = try Self.shown(build, width: width), rtl = try Self.shown(build, width: width, direction: .rightToLeft)
            for (one, other) in [(ltr.mark, rtl.mark), (ltr.spinner, rtl.spinner), (ltr.again, rtl.again)] where !one.isHidden {
                #expect(abs(Double(other.frame.minX) - (width - Double(one.frame.maxX))) < 0.5 && other.frame.minY == one.frame.minY, "\(one.frame) mirrored to \(other.frame)")
                #expect(Double(other.frame.minX) > width / 2, "\(other.frame) stays at the leading side")
            }
            let left = ltr.laid(width: width, now: now), right = rtl.laid(width: width, now: now)
            #expect(right.texts.map { $0.text.string } == left.texts.map { $0.text.string })
            #expect(right.texts.map { $0.rect } == left.texts.map { mirror($0.rect) }, "a text not mirrored: \(right.texts.map { $0.rect })")
            #expect(right.icons.map { $0.rect } == left.icons.map { mirror($0.rect) } && right.icons.map { $0.mark } == left.icons.map { $0.mark }, "an icon not mirrored")
            #expect(right.mark == mirror(left.mark) && right.bar == left.bar.map(mirror) && right.box == left.box.map(mirror), "the mark, the bar or the box not mirrored")
            #expect(right.again == left.again.map(mirror), "Build Again not mirrored")
            let bar = try #require(right.bar), filled = try #require(right.filled)
            #expect(filled.maxX == bar.maxX && filled.width < bar.width && right.filled == left.filled.map(mirror), "the fill at \(filled) in \(bar) does not run from the right")
        }
    }

    /// The shell tells the Environment's build card when the window goes off screen and comes back, wherever it tells the
    /// channels: off screen its time does not tick.
    @Test func theShellTellsTheBuildCardTheWindow() async throws {
        let desk = try Desk(["whoami"])
        let shell = try WelcomeViewTests.shell(desk, defaults: WelcomeViewTests.reached(), vault: OneSession(fde: "uday", lasts: AccountModelTests.month))
        var brought = 0, shows = false
        shell.bringForward = { _ in brought += 1 }
        shell.shown = { _ in shows }
        _ = shell.windowShouldClose(shell.window)
        #expect(shell.channels.environment.page.buildCard.away, "the window closed")
        _ = shell.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        #expect(!shell.channels.environment.page.buildCard.away && brought == 1, "the window open again")
        shell.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        #expect(shell.channels.environment.page.buildCard.away, "the window in the Dock")
        shell.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification))
        #expect(!shell.channels.environment.page.buildCard.away, "the window back from the Dock")
        shell.applicationDidHide(Notification(name: NSApplication.didHideNotification))
        #expect(shell.channels.environment.page.buildCard.away, "the app hidden")
        shell.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification))
        #expect(shell.channels.environment.page.buildCard.away, "the app shown again with its window closed")
        shows = true
        shell.applicationDidHide(Notification(name: NSApplication.didHideNotification))
        shell.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification))
        #expect(!shell.channels.environment.page.buildCard.away, "the app shown again")
        await shell.checking?.value
    }

    /// Build Again only for those who may build; while it is asked it says so.
    @Test func buildAgainIsOfferedOnlyToThoseWhoBuild() throws {
        #expect(try !Self.shown(Self.failed(), width: 600).again.isHidden)
        #expect(try Self.shown(Self.failed(builds: false), width: 600).again.isHidden)
        #expect(try Self.shown(Self.building, width: 600).again.isHidden)
        var asking = Self.failed()
        asking.asking = true
        #expect(try Self.shown(asking, width: 600).again.accessibilityLabel() == "\(TemplateWords.building), busy" && asking.lines.contains(TemplateWords.building))
    }
}
