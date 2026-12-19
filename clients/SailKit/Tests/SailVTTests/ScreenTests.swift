import Foundation
@testable import SailVT
import Testing

@Suite struct ScreenTests {
    @Test func theLoadedLibraryIsThePinnedOne() throws {
        #expect(LibraryVersion.loaded == "1.0.1")
        try LibraryVersion.check(LibraryVersion.loaded)
    }

    @Test(arguments: ["2.0.0", "1.0.0", "0.9.9", "1.0", "1.0.1-dev", ""])
    func aLibraryOfAnotherMajorOrOlderThan101IsRefusedNamingIt(_ reported: String) {
        #expect(throws: ScreenError.unsupportedLibrary(found: reported, required: "1.0.1")) {
            try LibraryVersion.check(reported)
        }
        #expect("\(ScreenError.unsupportedLibrary(found: reported, required: "1.0.1"))".contains("libghostty-vt \(reported) is loaded"))
    }

    @Test(arguments: ["1.0.1", "1.0.2", "1.3.0"])
    func aLaterLibraryOfMajorOneIsTaken(_ reported: String) throws {
        try LibraryVersion.check(reported)
    }

    @Test func aGridOfNoCellsOrAPaletteOfTheWrongSizeIsRefused() {
        #expect(throws: ScreenError.self) { try Screen(size: GridSize(columns: 0, rows: 24), scrollbackBytes: 0, palette: .dark) }
        #expect(throws: ScreenError.self) { try Screen(size: GridSize(columns: 80, rows: 70000), scrollbackBytes: 0, palette: .dark) }
        var palette = Palette.light
        palette.ansi.removeLast()
        #expect(throws: ScreenError.invalid("a palette names 16 colours, not 15")) {
            try Screen(size: GridSize(columns: 80, rows: 24), scrollbackBytes: 0, palette: palette)
        }
    }

    @Test func aFrameNamesTheRowsThatChangedSinceTheFrameBefore() throws {
        let screen = try screen(columns: 10, rows: 3)
        #expect(try screen.frame().changed == .all)
        #expect(try screen.frame().changed == .nothing)
        _ = screen.feed(Array("\r\n\nx".utf8))
        let frame = try screen.frame()
        guard case let .rows(rows) = frame.changed else {
            Issue.record("expected changed rows, got \(frame.changed)")
            return
        }
        #expect(rows.contains(2))
        #expect(frame.rows[2].cells[0].grapheme == "x")
        #expect(frame.cursor.position == CellPoint(x: 1, y: 2))
        #expect(try screen.frame().changed == .nothing)
        try screen.resize(GridSize(columns: 12, rows: 4))
        let resized = try screen.frame()
        #expect(resized.changed == .all)
        #expect(resized.size == GridSize(columns: 12, rows: 4))
        #expect(resized.rows.count == 4 && resized.rows.allSatisfy { $0.cells.count == 12 })
    }

    /// A line longer than its row goes on in the row below, which the row says; a line ended by
    /// CR LF does not, though it fills its row.
    @Test func aRowSaysWhenItsLineGoesOnBelow() throws {
        let screen = try Screen(size: GridSize(columns: 10, rows: 4), scrollbackBytes: 0, palette: .dark)
        _ = screen.feed(Array("src/very/long.ts:3\r\n0123456789\r\nend".utf8))
        let rows = try screen.frame().rows
        #expect(rows.map(\.wrapped) == [true, false, false, false], "\(rows.map(\.wrapped))")
        #expect(rows.map(\.continues) == [false, true, false, false], "\(rows.map(\.continues))")
    }

    /// R2-5: a line whose start has scrolled above the screen says so on its first row left.
    @Test func aRowSaysWhenItsLineBeganAbove() throws {
        let screen = try Screen(size: GridSize(columns: 10, rows: 2), scrollbackBytes: 0, palette: .dark)
        _ = screen.feed(Array("src/very/long.ts:3\r\nend".utf8))
        let rows = try screen.frame().rows
        #expect(rows.map(\.continues) == [true, false] && rows.map(\.wrapped) == [false, false], "\(rows.map(\.continues)) \(rows.map(\.wrapped))")
    }

    @Test func readingTheTextLeavesTheNextFramesChanges() throws {
        let screen = try screen(columns: 10, rows: 3)
        _ = try screen.frame()
        _ = screen.feed(Array("hi".utf8))
        #expect(try screen.text() == "hi")
        #expect(try screen.frame().changed == .rows([0]))
    }

    @Test func aCellsColoursAreTheOnesItIsDrawnIn() throws {
        let screen = try screen(columns: 10, rows: 1)
        _ = screen.feed(Array("\u{1b}[31ma\u{1b}[7mb\u{1b}[0;2;31mc\u{1b}[0md".utf8))
        let cells = try screen.frame().rows[0].cells
        let red = Palette.dark.ansi[1]
        let background = Palette.dark.background
        #expect(cells[0].foreground == red && cells[0].background == background)
        #expect(cells[1].foreground == background && cells[1].background == red)
        #expect(cells[1].attributes == .inverse)
        #expect(cells[2].foreground == red.blended(toward: background, by: 0.45))
        #expect(cells[2].attributes == .dim)
        #expect(cells[3].foreground == Palette.dark.foreground && cells[3].attributes.isEmpty)
    }

    @Test func aDeviceStatusRequestIsAnsweredWithTheCursorPlace() throws {
        let screen = try screen(columns: 20, rows: 5)
        #expect(screen.feed(Array("ab\u{1b}[6n".utf8)).reply == Array("\u{1b}[1;3R".utf8))
    }

    @Test func aReplayIsHistory() throws {
        let screen = try screen(columns: 20, rows: 3)
        _ = screen.feed(Array("before".utf8))
        screen.beginReplay()
        #expect(try screen.text() == "")
        let replayed = screen.feed(Array("\u{1b}[6n\u{07}\u{1b}]52;c;aGk=\u{07}\u{1b}]2;named\u{07}again".utf8))
        #expect(replayed.reply.isEmpty)
        #expect(replayed.events == [.title("named")])
        screen.endReplay()
        let live = screen.feed(Array("\u{07}\u{1b}[6n".utf8))
        #expect(live.events == [.bell])
        #expect(live.reply == Array("\u{1b}[1;6R".utf8))
        #expect(try screen.text() == "again")
    }

    /// A clipboard write of text is reported; one that is not valid UTF-8 is refused, never
    /// turned into U+FFFD on the person's clipboard.
    @Test func aClipboardWriteOfTextIsReportedAndOneNotTextIsRefused() throws {
        let screen = try screen(columns: 20, rows: 1)
        #expect(screen.feed(Array("\u{1b}]52;c;aGVsbG8=\u{07}".utf8)).events == [.clipboardWrite("hello")])
        #expect(screen.feed(Array("\u{1b}]52;c;/w==\u{07}".utf8)).events.isEmpty, "0xFF is no text")
    }

    /// A clipboard write over ``ClipboardWrite/largestText`` is refused and reported nowhere.
    @Test func aClipboardWriteOverTheBoundIsRefused() throws {
        let screen = try screen(columns: 20, rows: 1)
        let largest = String(repeating: "x", count: ClipboardWrite.largestText)
        let write = { (text: String) in Array("\u{1b}]52;c;\(Data(text.utf8).base64EncodedString())\u{07}".utf8) }
        #expect(screen.feed(write(largest)).events == [.clipboardWrite(largest)])
        #expect(screen.feed(write(largest + "x")).events.isEmpty)
    }

    /// Kitty graphics are off until the app draws images: a query (`a=q`) gets no answer, which the
    /// protocol's documentation says is how a terminal without support behaves ("query … followed
    /// by a request for the primary device attributes; if you get back an answer for the device
    /// attributes without also getting back an answer for the query the terminal does not support
    /// the kitty graphics protocol", sw.kovidgoyal.net/kitty/graphics-protocol, "Querying support").
    @Test func aKittyGraphicsQueryGetsNoAnswerOnlyTheDeviceAttributes() throws {
        let screen = try screen(columns: 20, rows: 1)
        let reply = String(decoding: screen.feed(Array("\u{1b}_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\u{1b}\\\u{1b}[c".utf8)).reply, as: UTF8.self)
        #expect(!reply.contains("\u{1b}_G"), "\(reply.debugDescription)")
        #expect(reply.hasPrefix("\u{1b}[?"), "the device attributes are answered: \(reply.debugDescription)")
    }

    /// XTVERSION names Sail, not "libghostty": a program that picks an image protocol by the
    /// terminal's name (yazi matches "ghostty") would otherwise send Kitty graphics, never drawn.
    @Test func xtversionNamesSail() throws {
        let screen = try screen(columns: 20, rows: 1)
        let reply = String(decoding: screen.feed(Array("\u{1b}[>q".utf8)).reply, as: UTF8.self)
        #expect(reply == "\u{1b}P>|Sail\u{1b}\\", "\(reply.debugDescription)")
    }

    @Test func aClipboardReadIsAnsweredEmpty() throws {
        let screen = try screen(columns: 20, rows: 1)
        #expect(screen.feed(Array("\u{1b}]52;c;?\u{07}".utf8)).reply == Array("\u{1b}]52;c;\u{07}".utf8))
    }

    @Test func aNotificationAndAWorkingDirectoryAreEvents() throws {
        let screen = try screen(columns: 20, rows: 1)
        let events = screen.feed(Array("\u{1b}]777;notify;Build;done\u{07}\u{1b}]7;file://box/srv\u{07}".utf8)).events
        #expect(events == [.notification(title: "Build", body: "done"), .workingDirectory("file://box/srv")])
    }

    /// Scenario 12: a prompt marked (OSC 133 A, then B) holds the cursor, from a shell that marks
    /// its commands (C); output begun (C) does not; and a shell that marks nothing is never at a
    /// prompt.
    @Test func theCursorIsAtAPromptOnlyWhileTheShellSaysSo() throws {
        let marked = try screen(columns: 20, rows: 3)
        #expect(!marked.cursorAtPrompt)
        _ = marked.feed(Array("\u{1b}]133;C\u{07}\u{1b}]133;D;0\u{07}\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}".utf8))
        #expect(marked.cursorAtPrompt)
        _ = marked.feed(Array("ls\r\n\u{1b}]133;C\u{07}".utf8))
        #expect(!marked.cursorAtPrompt)
        let unmarked = try screen(columns: 20, rows: 3)
        _ = unmarked.feed(Array("$ ".utf8))
        #expect(!unmarked.cursorAtPrompt)
    }

    /// A program's own record in the program status protocol (OSC 7501) names it, said at each report; a report without a name,
    /// its record cleared, a new prompt (once a name was given) and a full reset end it; another record's report is not taken. The protocol's query is answered once the callback is installed.
    @Test func aProgramNamesItselfUntilItIsDone() throws {
        let screen = try screen(columns: 20, rows: 3)
        let named = { (events: [ScreenEvent]) in events.filter { if case .status = $0 { false } else { true } } }
        let status = { (body: String) in named(screen.feed(Array("\u{1b}]7501;\(body)\u{07}".utf8)).events) }
        #expect(status("state=working:app=claude-code") == [.program("claude-code")])
        #expect(status("state=idle:app=claude-code") == [.program("claude-code")], "the same name again was not said")
        #expect(status("id=build:state=working:app=cargo").isEmpty, "another record's name was taken")
        #expect(status("state=clear:id=build").isEmpty)
        #expect(status("state=idle") == [.program(nil)])
        #expect(status("state=working:app=Codex") == [.program("codex")])
        #expect(status("state=clear") == [.program(nil)])
        #expect(status("state=working:app=codex") == [.program("codex")])
        #expect(screen.feed(Array("\u{1b}]133;A\u{07}".utf8)).events == [.program(nil), .shellMarked])
        #expect(screen.feed(Array("\u{1b}]133;A\u{07}".utf8)).events == [.shellMarked], "a prompt with no name given ended one")
        _ = status("state=working:app=agy")
        #expect(named(screen.feed(Array("\u{1b}c".utf8)).events) == [.program(nil)])
        let reply = String(decoding: screen.feed(Array("\u{1b}]7501;?\u{07}".utf8)).reply, as: UTF8.self)
        #expect(reply.hasPrefix("\u{1b}]7501;?"), "\(reply.debugDescription)")
    }

    /// A program's own record says what it is doing (OSC 7501's `state`), with what it needs where it is blocked (`kind`) and its
    /// line for people (`msg`, base64), at each report, after its name; another record's report is not taken, nor history's; a new
    /// prompt clears a record still blocked, and no other.
    @Test func aProgramSaysWhatItIsDoingAndWhatItNeeds() throws {
        let screen = try screen(columns: 20, rows: 3)
        let status = { (body: String) in screen.feed(Array("\u{1b}]7501;\(body)\u{07}".utf8)).events }
        #expect(status("state=working:app=codex") == [.program("codex"), .status(.working, message: "")])
        #expect(status("state=blocked:kind=permission:app=codex:msg=QXBwbHk/") == [.program("codex"), .status(.blocked(.permission), message: "Apply?")])
        #expect(status("state=blocked:kind=question") == [.program(nil), .status(.blocked(.question), message: "")])
        #expect(status("state=blocked:kind=auth") == [.program(nil), .status(.blocked(.auth), message: "")])
        #expect(status("state=blocked") == [.program(nil), .status(.blocked(nil), message: "")])
        #expect(status("state=done:app=codex") == [.program("codex"), .status(.done, message: "")])
        #expect(status("state=error:app=codex") == [.program("codex"), .status(.error, message: "")])
        #expect(status("state=idle:app=codex") == [.program("codex"), .status(.idle, message: "")])
        #expect(status("id=build:state=blocked:kind=question").isEmpty, "another record's state was taken")
        #expect(status("state=clear") == [.program(nil), .status(.clear, message: "")])
        _ = status("state=done:app=codex")
        #expect(screen.feed(Array("\u{1b}]133;A\u{07}".utf8)).events == [.program(nil), .shellMarked], "a prompt cleared a record that was not blocked")
        _ = status("state=blocked:kind=question:app=codex")
        #expect(screen.feed(Array("\u{1b}]133;A\u{07}".utf8)).events == [.program(nil), .status(.clear, message: ""), .shellMarked])
        #expect(screen.feed(Array("\u{1b}]133;A\u{07}".utf8)).events == [.shellMarked], "a prompt cleared a record twice")
        screen.beginReplay(resumed: true)
        #expect(status("state=blocked:kind=question:app=codex").isEmpty, "history's state was told")
    }

    /// A notification with no title (OSC 9) is one whose words are its body.
    @Test func aNotificationWithNoTitleIsItsBody() throws {
        let screen = try screen(columns: 20, rows: 1)
        #expect(screen.feed(Array("\u{1b}]9;Build finished\u{07}".utf8)).events == [.notification(title: "", body: "Build finished")])
    }

    /// A shell's marks of a command's start and end and of a prompt (OSC 133 C, D, A) are told, its input's (B) not; history's
    /// never.
    @Test func theShellsMarksAreToldLiveOnly() throws {
        let screen = try screen(columns: 20, rows: 3)
        #expect(screen.feed(Array("\u{1b}]133;C\u{07}x\u{1b}]133;D;0\u{07}\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}".utf8)).events == [.shellMarked, .shellMarked, .shellMarked])
        screen.beginReplay(resumed: true)
        #expect(screen.feed(Array("\u{1b}]133;C\u{07}\u{1b}]7501;state=working:app=codex\u{07}".utf8)).events.isEmpty)
    }

    /// Only a name is taken from a program: letters, digits, `.`, `_` and `-`, at most 64, in lower case.
    @Test func aProgramsNameIsOnlyAName() {
        #expect(ProgramStatus.app("Claude-Code") == "claude-code" && ProgramStatus.app("node_1.2") == "node_1.2")
        #expect(ProgramStatus.app("") == nil && ProgramStatus.app("a b") == nil && ProgramStatus.app("\u{202e}x") == nil)
        #expect(ProgramStatus.app(String(repeating: "a", count: 64)) != nil && ProgramStatus.app(String(repeating: "a", count: 65)) == nil)
    }

    @Test func aFocusReportGoesOnlyToAProgramThatAskedForThem() throws {
        let screen = try screen(columns: 20, rows: 1)
        #expect(screen.focus(false).isEmpty)
        _ = screen.feed(Array("\u{1b}[?1004h".utf8))
        #expect(screen.focus(false) == Array("\u{1b}[O".utf8))
        #expect(screen.focus(true) == Array("\u{1b}[I".utf8))
    }

    @Test func aSizeReportAnswersTheGridAndItsPixels() throws {
        let screen = try screen(columns: 30, rows: 4)
        try screen.setCellPixels(width: 9, height: 18)
        #expect(screen.feed(Array("\u{1b}[18t".utf8)).reply == Array("\u{1b}[8;4;30t".utf8))
        #expect(screen.feed(Array("\u{1b}[14t".utf8)).reply == Array("\u{1b}[4;72;270t".utf8))
    }

    /// Ghostty's default: a cursor blinks unless the program asks for a steady one (DECSCUSR 2, 4
    /// or 6, or mode 12 reset); its default style (`CSI 0 q`) and a full reset blink again.
    @Test func theCursorBlinksUnlessTheProgramAsksForASteadyOne() throws {
        let screen = try screen(columns: 20, rows: 3)
        #expect(try screen.frame().cursor.blinking, "a new terminal's cursor blinks")
        for (sequence, blinking) in [("\u{1b}[2 q", false), ("\u{1b}[0 q", true), ("\u{1b}[6 q", false), ("\u{1b}[5 q", true), ("\u{1b}[?12l", false), ("\u{1b}c", true)] {
            _ = screen.feed(Array(sequence.utf8))
            #expect(try screen.frame().cursor.blinking == blinking, "after \(sequence.debugDescription)")
        }
    }

    @Test func selectAllTakesEveryLineTheScrollbackIncluded() throws {
        let screen = try screen(columns: 20, rows: 3)
        _ = screen.feed(Array("first\r\nsecond\r\nthird\r\nfourth".utf8))
        #expect(screen.select(.all))
        #expect(screen.selectedText()?.hasPrefix("first\nsecond\nthird\nfourth") == true, "\(screen.selectedText() ?? "nil")")
    }

    @Test func aWordALineAndARangeAreSelected() throws {
        let screen = try screen(columns: 20, rows: 3)
        _ = screen.feed(Array("hello brave world\r\nsecond line".utf8))
        #expect(screen.selectedText() == nil)
        #expect(!screen.hasSelection)
        #expect(screen.select(.word(at: CellPoint(x: 7, y: 0))))
        #expect(screen.hasSelection)
        #expect(screen.selectedText() == "brave")
        #expect(try screen.frame().rows[0].cells[6 ... 10].allSatisfy(\.selected))
        #expect(screen.select(.line(at: CellPoint(x: 2, y: 1))))
        #expect(screen.selectedText() == "second line")
        #expect(screen.select(.range(from: CellPoint(x: 12, y: 0), to: CellPoint(x: 5, y: 1))))
        #expect(screen.selectedText() == "world\nsecond")
        screen.clearSelection()
        #expect(screen.selectedText() == nil)
        #expect(!screen.select(.word(at: CellPoint(x: 25, y: 0))))
    }

    /// A selection extended by words or lines takes whole ones at both ends, in either direction.
    @Test func aSelectionExtendsByWholeWordsOrLines() throws {
        let screen = try screen(columns: 20, rows: 3)
        _ = screen.feed(Array("hello brave world\r\nsecond line".utf8))
        let brave = CellPoint(x: 7, y: 0)
        let line = CellPoint(x: 9, y: 1)
        for (from, to) in [(brave, line), (line, brave)] {
            #expect(screen.select(.words(from: from, to: to)))
            #expect(screen.selectedText() == "brave world\nsecond line")
            #expect(screen.select(.lines(from: from, to: to)))
            #expect(screen.selectedText() == "hello brave world\nsecond line")
        }
        #expect(!screen.select(.words(from: brave, to: CellPoint(x: 25, y: 0))))
    }

    @Test func theMouseIsReportedOnlyToAProgramThatTracksIt() throws {
        let screen = try screen(columns: 20, rows: 5)
        try screen.setCellPixels(width: 10, height: 20)
        let press = MouseInput(action: .press, button: .left, x: 35, y: 45)
        #expect(screen.encode(press).isEmpty)
        _ = screen.feed(Array("\u{1b}[?1000h\u{1b}[?1006h".utf8))
        #expect(screen.encode(press) == Array("\u{1b}[<0;4;3M".utf8))
        #expect(screen.encode(MouseInput(action: .release, button: .left, x: 35, y: 45)) == Array("\u{1b}[<0;4;3m".utf8))
    }

    @Test func aScrollIsTheWheelArrowsOrTheViewport() throws {
        let screen = try screen(columns: 20, rows: 3)
        try screen.setCellPixels(width: 10, height: 20)
        _ = screen.feed(Array((1 ... 10).map { "line \($0)" }.joined(separator: "\r\n").utf8))
        #expect(screen.scroll(lines: -2, x: 0, y: 0).isEmpty)
        #expect(try screen.text() == "line 6\nline 7\nline 8")
        screen.scrollToBottom()
        _ = screen.feed(Array("\u{1b}[?1049h\u{1b}[?1007h".utf8))
        #expect(screen.scroll(lines: 2, x: 0, y: 0) == Array("\u{1b}[B\u{1b}[B".utf8))
        _ = screen.feed(Array("\u{1b}[?1000h\u{1b}[?1006h".utf8))
        #expect(screen.scroll(lines: -1, x: 15, y: 25) == Array("\u{1b}[<64;2;2M".utf8))
    }

    private func screen(columns: Int, rows: Int) throws -> Screen {
        try Screen(size: GridSize(columns: columns, rows: rows), scrollbackBytes: 1 << 20, palette: .dark)
    }
}
