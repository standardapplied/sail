import SailSurface
import SailTerminal
@testable import SailTouchTerminalDemo
import SailVT
import Testing

@MainActor
struct DemoTests {
    @Test func theLaunchArgumentsChooseWhatTheDemoShows() throws {
        #expect(TerminalDemo(arguments: ["SailPhone", "-fake"]) == nil)
        #expect(try #require(TerminalDemo(arguments: ["SailPhone", "-fake-terminal"])).mode == .shell)
        #expect(try #require(TerminalDemo(arguments: ["x", "-fake-terminal-tui"])).mode == .tui)
        #expect(try #require(TerminalDemo(arguments: ["x", "-fake-terminal-ended"])).mode == .ended)
        let both = try #require(TerminalDemo(arguments: ["x", "-fake-terminal", "-fake-terminal-keyboard", "-fake-terminal-select"]))
        #expect(both.keyboard && both.selected && both.mode == .shell)
    }

    @Test func theDemoSignsInAtTheTerminals() throws {
        let model = try #require(TerminalDemo(arguments: ["x", "-fake-terminal"])).model()
        #expect(model.me != nil && model.selection == .terminals)
    }

    @Test func theShellShowsItsColourAndEchoesWhatIsTyped() throws {
        let link = try DemoLink(size: GridSize(columns: 49, rows: 30))
        let text = try Screen.text(of: link.screen.frame().rows)
        #expect(text.contains("git status -sb") && text.contains("Build complete!") && text.contains("Sources"))
        let rows = try link.screen.frame().rows
        #expect(rows[0].cells.first?.grapheme == "u", "the prompt starts the first row")
        link.send(KeyInput(key: .unidentified, text: "l"))
        link.send(KeyInput(key: .unidentified, text: "s"))
        #expect(try Screen.text(of: link.screen.frame().rows).contains("$ ls"))
        link.send(KeyInput(key: .backspace))
        link.send(KeyInput(key: .enter))
        #expect(try Screen.text(of: link.screen.frame().rows).contains("command not found"))
    }

    @Test func aFullScreenProgramFillsTheScreenAndLeavesOnQ() throws {
        let link = try DemoLink(size: GridSize(columns: 49, rows: 30), fullScreen: true)
        let text = try Screen.text(of: link.screen.frame().rows)
        #expect(text.contains("PID COMMAND") && text.contains("swift-build") && text.contains("Quit"))
        link.send(KeyInput(key: .unidentified, text: "q"))
        #expect(try Screen.text(of: link.screen.frame().rows).contains("Build complete!"))
    }

    @Test func aWordCanBeSelected() throws {
        let link = try DemoLink(size: GridSize(columns: 49, rows: 30))
        link.selectListing()
        #expect(link.screen.hasSelection && link.screen.selectedText() == "Sources")
    }
}
