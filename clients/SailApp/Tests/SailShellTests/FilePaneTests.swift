import AppKit
import Foundation
import SailFiles
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import SailTerminalView
import SailTerminalWire
import SailVT
import SailWorkbench
import Testing

/// A workspace's file pane, beside its terminals: typed in once whole, following the file while
/// clean, saying so while unsaved and never replacing typed text by itself, writing nothing without
/// a save; ⌘W closes the file, never a terminal; the keys move to it as between panes.
@MainActor @Suite(.serialized) struct FilePaneTests {
    static let path = FilesPanelTests.root + "/tide.ts"
    /// The windows the tests' workbenches are in, kept while the suite runs.
    static var windows: [NSWindow] = []

    /// A shell with the files panel shown over a door holding `name` (`tide.ts`) as `text`, at the
    /// root or in `folder` (opened in the tree), the file opened; the workbench in a window of its
    /// own, so the keys have somewhere to be.
    static func opened(_ text: [UInt8], named name: String = "tide.ts", in folder: String? = nil, width: Double = 1180) async throws -> (FakeRunnerDoor, ShellApp, WorkbenchView, FilesPanel, FilePane) {
        let door = try FakeRunnerDoor(person: "uday")
        let tide = FileEntry(name: FileName(name), kind: .known(.file), target: .known(.none), size: Int64(text.count), mtimeNanos: 0, mode: 0o100644)
        let holder = folder.map { FilesPanelTests.root + "/" + $0 }, file = (holder ?? FilesPanelTests.root) + "/" + name
        if let folder, let holder {
            door.setFolder(FilesPanelTests.root, [FilesPanelTests.folder(folder)])
            door.setFolder(holder, [tide])
        } else {
            door.setFolder(FilesPanelTests.root, [tide])
        }
        door.setFile(file, text)
        let (shell, bench) = try FilesPanelTests.shell(door, width: width)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        bench.removeFromSuperview()
        window.contentView = bench
        windows.append(window)
        bench.setFrameSize(NSSize(width: width, height: 600))
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        #expect(await RunnerTabTests.until(10) { panel.list.numberOfRows == 1 }, "the tree never listed its root")
        if let holder {
            panel.toggle(FileName(holder))
            #expect(await RunnerTabTests.until(10) { panel.list.numberOfRows == 2 }, "the tree never listed \(holder)")
        }
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane })
        return (door, shell, bench, panel, pane)
    }

    @Test func aFileOpensBesideTheTerminalsTypedInOnlyOnceWhole() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\ntwo\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.string == "one\ntwo\n" && pane.editor.isEditable }, "shown: \(pane.editor.string)")
        bench.layoutSubtreeIfNeeded()
        let terminal = try #require(bench.focused)
        #expect(pane.frame.minX >= terminal.frame.maxX && pane.frame.width >= WorkbenchView.filePaneLeast, "the pane at \(pane.frame) is not beside the terminal at \(terminal.frame)")
        #expect(!pane.unsaved)
    }

    /// The file pane lays out in the workbench's direction from when it is made and turns when the
    /// workbench does, with no layout pass between, as the bar and the panels do; its code stays
    /// left to right.
    @Test func theFilePaneTakesTheWorkbenchsDirection() async throws {
        let (_, _, bench, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(pane.userInterfaceLayoutDirection == .leftToRight && pane.editor.userInterfaceLayoutDirection == .leftToRight)
        bench.userInterfaceLayoutDirection = .rightToLeft
        #expect(pane.userInterfaceLayoutDirection == .rightToLeft, "the open file did not turn with the workbench")
        pane.onClose(false)
        #expect(panel.openFile(FileName(Self.path)))
        let again = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane })
        #expect(again !== pane && again.userInterfaceLayoutDirection == .rightToLeft, "a file opened right to left was made left to right")
        #expect(again.editor.userInterfaceLayoutDirection == .leftToRight, "the code turned right to left with the pane")
    }

    /// A tree row's ⋯ and the bar's over it stand on one vertical line, both directions: two of
    /// the same glyph over each other that miss by a few points read as a mistake.
    @Test func theTreesMoreStandsUnderTheBarsMore() async throws {
        let (_, _, bench, panel, _) = try await Self.opened(Array("one\n".utf8))
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            bench.userInterfaceLayoutDirection = direction
            bench.setFrameSize(bench.frame.size)
            panel.list.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            bench.layoutSubtreeIfNeeded()
            panel.list.layoutSubtreeIfNeeded()
            func mores(_ view: NSView) -> [SailButton] {
                view.subviews.flatMap { ($0 as? SailButton).map { [$0] } ?? mores($0) }.filter { $0.accessibilityLabel() == "More" && !$0.isHiddenOrHasHiddenAncestor }
            }
            let row = try #require(mores(panel.list).first, "\(direction): the chosen row shows no ⋯")
            let centre = { (button: NSView) in Double(button.convert(button.alignmentRect(forFrame: button.bounds), to: bench).midX) }
            #expect(abs(centre(row) - centre(bench.bar.more)) <= 0.5, "\(direction): the row's ⋯ is centred at \(centre(row)), the bar's at \(centre(bench.bar.more))")
        }
    }

    /// F14: clean, the workspace's change is shown; typed in, the dot is on the title and the row,
    /// a change underneath only says so, and Discard Mine takes the workspace's text.
    @Test func aCleanPaneFollowsAndAnUnsavedOneSaysSo() async throws {
        let (door, _, _, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        door.setFile(Self.path, Array("two\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.string == "two\n" }, "a clean pane did not follow: \(pane.editor.string)")
        pane.editor.setSelectedRange(NSRange(location: 4, length: 0))
        pane.editor.insertText("mine", replacementRange: NSRange(location: 4, length: 0))
        #expect(pane.unsaved && panel.unsaved == FileName(Self.path), "typing did not mark the pane and its row unsaved")
        door.setFile(Self.path, Array("theirs\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "Changed on the workspace while you typed." }, "the change underneath was not said")
        #expect(pane.editor.string == "two\nmine", "an unsaved pane was replaced: \(pane.editor.string)")
        pane.layoutSubtreeIfNeeded()
        let line = try #require(pane.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Changed on the workspace while you typed." })
        #expect(line.frame.width >= line.attributedStringValue.size().width, "the line's words are cut: \(line.frame.width) pt for \(line.attributedStringValue.size().width)")
        pane.discardPressed()
        #expect(await RunnerTabTests.until(10) { pane.editor.string == "theirs\n" && !pane.unsaved && panel.unsaved == nil })
    }

    /// A newline typed near the top renumbers every line below it.
    @Test func aTypedNewlineRenumbersTheLinesBelow() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\ntwo\nthree\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        bench.layoutSubtreeIfNeeded()
        #expect(pane.lineNumbers.rows.map(\.number).prefix(3) == [1, 2, 3])
        pane.editor.insertText("\n", replacementRange: NSRange(location: 0, length: 0))
        bench.layoutSubtreeIfNeeded()
        let rows = pane.lineNumbers.rows
        #expect(rows.map(\.number).prefix(4) == [1, 2, 3, 4], "after a newline at the top the lines read \(rows.map(\.number))")
    }

    /// A changed line that wraps is barred along every row it takes, its number on its first.
    @Test func aWrappedChangedLineIsBarredAlongEveryRow() async throws {
        let (door, _, bench, _, pane) = try await Self.opened(Array("short\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let long = "short\n" + String(repeating: "a long line that wraps ", count: 30) + "\nend\n"
        door.setFile(Self.path, Array(long.utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.string == long })
        bench.layoutSubtreeIfNeeded()
        let rows = pane.lineNumbers.rows
        let first = try #require(rows.first { $0.number == 1 }), wrapped = try #require(rows.first { $0.number == 2 })
        #expect(wrapped.barred && !first.barred && wrapped.height > first.height * 1.5, "the wrapped line's bar spans \(wrapped.height) pt against a row's \(first.height): \(rows)")
    }

    /// The sheet bars each differing line in its gutter and fills none, and says when the
    /// workspace's text was read.
    @Test func theSheetBarsItsLinesAndSaysWhenTheirsWasRead() throws {
        let read = Date(timeIntervalSince1970: 1_700_000_000)
        let sheet = ConflictSheet(name: "tide.ts", theirs: "same\ntheirs\n", theirsRead: read, yours: "same\nmine\n", deleted: false, look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        let filled = [sheet.theirsView, sheet.yoursView].contains { view in
            var found = false
            view.textStorage?.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: view.textStorage?.length ?? 0)) { value, _, _ in found = found || value != nil }
            return found
        }
        #expect(!filled, "a differing line was filled rather than barred")
        let rulers = [sheet.theirsView, sheet.yoursView].compactMap { $0.enclosingScrollView?.verticalRulerView as? LineNumbers }
        #expect(rulers.count == 2 && rulers.allSatisfy { $0.barred == IndexSet(integer: 2) }, "the differing line is not barred on both sides")
        #expect([sheet.theirsView, sheet.yoursView].allSatisfy { $0.enclosingScrollView is QuietScrollView })
        let time = DateFormatter.localizedString(from: read, dateStyle: .none, timeStyle: .short)
        #expect(Self.words(in: sheet.contentView).contains("Theirs  on the workspace, \(time)"), "\(Self.words(in: sheet.contentView))")
    }

    static func words(in view: NSView?) -> [String] {
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { words(in: $0) }
    }

    /// The look's tokens as colours, read from every token it holds.
    static func tokens(_ look: Look) -> Set<RGB> {
        func collect(_ value: Any) -> [RGB] {
            if let rgb = value as? RGB { return [rgb] }
            if let tint = value as? Tint { return [tint.rgb] }
            return Mirror(reflecting: value).children.flatMap { collect($0.value) }
        }
        return Set(collect(look))
    }

    static func rgb(_ colour: NSColor?) -> RGB? {
        guard let colour = colour?.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> UInt8 {
            UInt8(max(0, min(255, (Double(value) * 255).rounded())))
        }
        return RGB(red: byte(colour.redComponent), green: byte(colour.greenComponent), blue: byte(colour.blueComponent))
    }

    /// Every colour a shown view paints with: its layer's fill and edge, a text field's and a text
    /// view's ink and fill, with the view that paints it.
    static func colours(in view: NSView) -> [(String, RGB)] {
        guard !view.isHidden else { return [] }
        var found: [(String, RGB)] = []
        let name = "\(type(of: view))"
        if let fill = view.layer?.backgroundColor, let rgb = rgb(NSColor(cgColor: fill)), (NSColor(cgColor: fill)?.alphaComponent ?? 0) > 0 { found.append((name + " fill", rgb)) }
        if let layer = view.layer, layer.borderWidth > 0, let edge = layer.borderColor, let rgb = rgb(NSColor(cgColor: edge)) { found.append((name + " edge", rgb)) }
        if let field = view as? NSTextField, !field.stringValue.isEmpty, let rgb = rgb(field.textColor) { found.append((name + " \"\(field.stringValue.prefix(24))\"", rgb)) }
        if let text = view as? NSTextView {
            let drawn = (text.textStorage?.length ?? 0) > 0 ? text.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor : nil
            if let rgb = rgb(drawn ?? text.textColor) { found.append((name + " ink", rgb)) }
            if text.drawsBackground, let rgb = rgb(text.backgroundColor) { found.append((name + " fill", rgb)) }
        }
        return found + view.subviews.flatMap { colours(in: $0) }
    }

    /// A change of look reaches every surface the workbench shows (the terminals, the tree, the file
    /// pane and its divider, the conflict sheet over them): after light to dark, no view paints a
    /// colour only light has, so a new surface that forgets the look fails here on its own.
    @Test func aChangeOfLookReachesEverySurface() async throws {
        let (door, shell, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("mine", replacementRange: NSRange(location: 0, length: 0))
        door.setFile(Self.path, Array("theirs\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "Changed on the workspace while you typed." })
        #expect(bench.compareFile())
        let window = try #require(bench.window)
        #expect(await RunnerTabTests.until(5) { window.attachedSheet != nil }, "the sheet did not come up")
        shell.apply(.dark)
        bench.layoutSubtreeIfNeeded()
        let lightOnly = Self.tokens(.light).subtracting(Self.tokens(.dark))
        let painted = Self.colours(in: bench) + (window.attachedSheet?.contentView.map(Self.colours) ?? [])
        let stale = painted.filter { lightOnly.contains($0.1) }
        #expect(stale.isEmpty, "light's colours after the switch to dark: \(stale.map { "\($0.0) \($0.1)" })")
        let names = painted.map(\.0)
        let walked = ["FilePane fill", "PaneTextView ink", "Keep one version"].filter { surface in !names.contains { $0.contains(surface) } }
        #expect(walked.isEmpty, "the walk never reached \(walked): \(names)")
        window.attachedSheet.map { window.endSheet($0) }
    }

    /// The file's text scrolls under the design system's quiet overlay scroller whatever "Show
    /// scroll bars" says: no lane beside the files panel's separator, the text the scroll view's
    /// full width, the scroller in the pane's look.
    @Test func theFileScrollsUnderAnOverlayScrollerWithNoLane() throws {
        let entry = FileEntry(name: "tide.ts", kind: .known(.file), target: .known(.none), size: 4, mtimeNanos: 0, mode: 0o100644)
        let pane = FilePane(path: FileName(Self.path), entry: entry, workspace: "dock", look: .light, mono: try LabelFont(directory: LookTests.fonts), titles: try TitleFont(directory: LookTests.fonts))
        pane.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        pane.scroll.scrollerStyle = .legacy
        pane.scroll.tile()
        let scroller = try #require(pane.scroll.verticalScroller as? QuietScroller, "the file scrolls under \(String(describing: pane.scroll.verticalScroller))")
        #expect(pane.scroll.scrollerStyle == .overlay, "Always show scroll bars gave the file a lane")
        #expect(abs(Double(pane.scroll.contentView.frame.maxX) - Double(pane.scroll.bounds.maxX)) <= 0.5, "the text stops at \(pane.scroll.contentView.frame.maxX), short of \(pane.scroll.bounds.maxX)")
        pane.look = .dark
        #expect(scroller.look == .dark, "the scroller stayed in the light look")
    }

    /// Right to left the pane's title and line mirror and read from the right; back left to right,
    /// they read from the left again.
    @Test func thePanesTitleMirrorsRightToLeftAndBack() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let header = pane.header
        bench.userInterfaceLayoutDirection = .rightToLeft
        bench.apply()
        bench.layoutSubtreeIfNeeded()
        #expect(header.name.frame.minX > header.bounds.midX && header.name.alignment == .right, "right to left, the name at \(header.name.frame) reads from the left")
        #expect(header.close.frame.maxX < header.name.frame.minX, "right to left, Close at \(header.close.frame) is not before the name")
        bench.userInterfaceLayoutDirection = .leftToRight
        bench.apply()
        bench.layoutSubtreeIfNeeded()
        #expect(header.name.frame.maxX < header.bounds.midX && header.name.alignment == .left, "back left to right, the name at \(header.name.frame) stayed mirrored")
    }

    /// Every shown surface as laid out: its kind, its frame in `root`, and a text field's alignment,
    /// in the order the views stand.
    static func layout(of view: NSView, in root: NSView) -> [String] {
        guard !view.isHidden, !(view is NSTextView) else { return [] }
        let frame = view.convert(view.bounds, to: root).integral
        let alignment = (view as? NSTextField).map { " aligned \($0.alignment.rawValue)" } ?? ""
        return ["\(type(of: view)) \(frame)\(alignment)"] + view.subviews.flatMap { layout(of: $0, in: root) }
    }

    /// A change of direction and back leaves every surface the workbench shows (the tree, the
    /// terminals, the file pane and its divider) as it was, frame for frame and aligned the same;
    /// right to left, the pane's title and line stand mirrored. No surface can keep the other
    /// direction's layout.
    @Test func aChangeOfDirectionAndBackLeavesEverySurfaceAsItWas() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        bench.layoutSubtreeIfNeeded()
        let before = Self.layout(of: bench, in: bench)
        let chrome = { (pane.subviews + pane.header.subviews).filter { !$0.isHidden && ($0 is NSTextField || $0 is SailButton) && $0.frame.minY < FilePane.lineHeight } }
        let mirror = { (view: NSView) in view.superview === pane.header ? pane.header : pane }
        let leftToRight = chrome().map { ($0, $0.convert($0.bounds, to: mirror($0))) }
        bench.userInterfaceLayoutDirection = .rightToLeft
        bench.apply()
        bench.layoutSubtreeIfNeeded()
        for (view, frame) in leftToRight {
            let within = mirror(view), mirrored = view.convert(view.bounds, to: within)
            #expect(abs(Double(mirrored.minX) - (Double(within.bounds.width) - Double(frame.maxX))) < 1, "right to left, \(type(of: view)) at \(mirrored) does not mirror \(frame)")
        }
        bench.userInterfaceLayoutDirection = .leftToRight
        bench.apply()
        bench.layoutSubtreeIfNeeded()
        let after = Self.layout(of: bench, in: bench)
        let moved = zip(before, after).filter { $0 != $1 }.map { "\($0.0) became \($0.1)" }
        #expect(moved.isEmpty && before.count == after.count, "back left to right, surfaces kept the other direction's layout: \(moved.prefix(8))")
    }

    /// The open file's header stands in the bar's one row, over the file pane's column and level
    /// with the files panel's head, the pane's divider running up through the bar; the pane's text
    /// starts directly under the bar, nothing of a second header in it; Close there closes the file
    /// and takes the header out of the bar.
    @Test func theFilesHeaderStandsInTheBarsRowOverItsPane() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        bench.layoutSubtreeIfNeeded()
        let bar = bench.bar, header = pane.header
        try #require(header.superview === bar && bar.fileHeader === header, "the header is not in the bar")
        let inWindow = { (view: NSView) in view.convert(view.bounds, to: nil) }
        let row = inWindow(bar), head = inWindow(header), column = inWindow(pane), root = inWindow(bar.root)
        #expect(abs(Double(head.maxY - row.maxY)) < 0.5 && abs(Double(head.height) - (WorkbenchBar.height - Look.hairline)) < 0.5, "the header at \(head) is not the bar's row \(row)")
        #expect(Double(head.minX) >= Double(column.minX) + 11.5 && Double(head.maxX) <= Double(column.maxX) - 11.5, "the header at \(head) is not in the pane's column \(column)")
        #expect(abs(Double(inWindow(header.name).midY - root.midY)) < 1, "the file's name at \(inWindow(header.name)) is not level with the files head's \(root)")
        #expect(abs(Double(column.maxY - row.minY)) < 0.5, "the pane starts at \(column.maxY), not under the bar at \(row.minY)")
        let view = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id] }), line = try #require(bar.fileColumn?.line, "no divider line in the bar")
        let divider = inWindow(view.stage.divider), drawn = Double(bar.convert(NSPoint(x: line, y: 0), to: nil).x)
        #expect(drawn > Double(divider.minX) && drawn + 1 < Double(divider.maxX), "the bar's line at \(drawn) is not the divider's \(divider)")
        let inPane = Self.descendants(of: pane)
        #expect(!inPane.contains { ($0 as? NSTextField)?.stringValue == "tide.ts" } && !inPane.contains { ($0 as? SailButton)?.title == "Close" || $0 === header.close }, "a second header stands in the pane")
        #expect(Double(pane.scroll.frame.minY) == 0, "the text starts \(pane.scroll.frame.minY) pt into the pane")
        #expect(NSApp.sendAction(try #require(header.close.action), to: header.close.target, from: header.close), "Close reached nothing")
        #expect(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane } == nil && header.superview == nil && bar.fileHeader == nil, "Close left the file or its header")
    }

    /// A double-click on the divider between the terminals and the file, which a drag moved, gives the file its own width again.
    @Test func aDoubleClickOnTheDividerGivesTheFileItsWidthAgain() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let view = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id] })
        #expect(await RunnerTabTests.until { view.stage.slide == nil }, "the file never ended its slide")
        bench.layoutSubtreeIfNeeded()
        let own = Double(pane.frame.width)
        view.stage.divider.onDrag(-120)
        bench.layoutSubtreeIfNeeded()
        try #require(abs(Double(pane.frame.width) - own - 120) < 1, "the drag left the file \(pane.frame.width) wide, from \(own)")
        view.stage.divider.onReset()
        bench.layoutSubtreeIfNeeded()
        #expect(abs(Double(pane.frame.width) - own) < 0.5, "the double-click left the file \(pane.frame.width) wide, not \(own)")
    }

    /// The bar's row narrowed: the session's line is cut first, at its end, whole on hover; then
    /// the file's folder, at its head; the file's name last; Close is whole at every width.
    @Test func aNarrowRowCutsTheLineThenTheFoldersThenTheName() throws {
        let bar = WorkbenchBar(ink: ChatInk(look: .light, mono: try LabelFont(directory: LookTests.fonts)))
        let header = FileHeader(look: .light)
        header.title(folder: "clients/SailApp/Sources/SailShell/", file: "WorkbenchFilePane.swift", path: "/home/dev/workspace/clients/SailApp/Sources/SailShell/WorkbenchFilePane.swift")
        bar.show(BarWords(place: "Claude Code · a-workspace-with-a-long-name · a-project-with-a-long-name · started 1:19 PM"))
        bar.fileHeader = header
        func laid(width: Double, column: Double) -> (place: Bool, folder: Bool, name: Bool) {
            bar.frame = NSRect(x: 0, y: 0, width: width, height: WorkbenchBar.height)
            let start = bar.userInterfaceLayoutDirection == .rightToLeft ? 0 : width - column
            bar.fileColumn = WorkbenchBar.FileColumn(minX: start, maxX: start + column, line: start == 0 ? column + 2.5 : start - 3.5)
            bar.layoutSubtreeIfNeeded()
            header.layoutSubtreeIfNeeded()
            let close = header.close.alignmentRect(forFrame: header.close.frame)
            #expect(!header.close.isHidden && close.minX >= 0 && close.maxX <= header.bounds.width + 0.5 && close.width >= header.close.intrinsicContentSize.width - 0.5, "at \(width) with \(column) for the file, Close at \(close) in \(header.bounds)")
            func cut(_ label: NSTextField) -> Bool { label.isHidden || Double(label.frame.width) < Double(FilePane.measured(label).width) - 0.5 }
            return (cut(bar.place), cut(header.folder), cut(header.name))
        }
        let wide = laid(width: 1600, column: 700)
        #expect(!wide.place && !wide.folder && !wide.name, "wide, something is cut: \(wide)")
        let line = laid(width: 1000, column: 600)
        #expect(line.place && !line.folder && !line.name, "the line is not cut first: \(line)")
        #expect(bar.place.tip == "Claude Code · a-workspace-with-a-long-name · a-project-with-a-long-name · started 1:19 PM" && bar.place.tooltip?.shows == true, "the cut line does not say itself whole")
        let folder = laid(width: 800, column: 400)
        #expect(folder.place && folder.folder && !folder.name, "the folder is not cut before the name: \(folder)")
        #expect(header.folder.tooltip?.shows == true && header.folder.tip == "/home/dev/workspace/clients/SailApp/Sources/SailShell/WorkbenchFilePane.swift" && header.name.tooltip?.shows != true, "the cut folder does not say the path whole")
        let name = laid(width: 500, column: 160)
        #expect(name.folder && name.name, "the name is whole in no room: \(name)")
        bar.userInterfaceLayoutDirection = .rightToLeft
        let mirrored = laid(width: 800, column: 400)
        #expect(mirrored == folder && header.frame.maxX < bar.place.frame.minX, "right to left, the header at \(header.frame) is not before the line \(bar.place.frame): \(mirrored)")
    }

    /// A file slides in from the files panel's side over the terminals, its header fading in the
    /// bar, the keys in its text as before; the terminal beside it is laid out once, as the slide
    /// ends (its completion), so its grid takes one resize. Closed, it slides out, the terminal
    /// laid out once more as it ends and given the keys at once.
    @Test func aFileSlidesInAndOutAndTheTerminalIsLaidOutOnceAtTheEnd() async throws {
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        let (bench, panel, view, file) = try await Self.slideReady(motion: true)
        let terminal = try #require(bench.focused)
        let resized = Self.frameChanges(of: terminal.terminal)
        defer { NotificationCenter.default.removeObserver(resized.observer) }
        let before = terminal.frame
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(view.stage.pane), slide = try #require(view.stage.slide, "no slide as the file opened")
        bench.layoutSubtreeIfNeeded()
        #expect(slide.opening && slide.moving && pane.header.layer?.animation(forKey: "slide") != nil && pane.layer?.mask != nil, "the pane does not slide in")
        #expect(terminal.frame == before && resized.count() == 0 && view.stage.divider.isHidden, "the terminal moved during the slide: \(terminal.frame), \(resized.count()) changes")
        #expect(Double(pane.frame.maxX) <= view.stage.panel.map { Double($0.frame.minX) } ?? .infinity && pane.frame.minX > before.minX && bench.window?.firstResponder === pane.editor, "the pane at \(pane.frame) is not at its place with the keys")
        slide.finish()
        bench.layoutSubtreeIfNeeded()
        #expect(view.stage.slide == nil && pane.layer?.animation(forKey: "slide") == nil && pane.layer?.mask == nil && !view.stage.divider.isHidden, "the slide did not end")
        #expect(resized.count() == 1 && terminal.frame.maxX <= pane.frame.minX, "the terminal was laid out \(resized.count()) times, at \(terminal.frame)")
        #expect(bench.filePaneShown?.sliding == false && bench.bar.fileHeader === pane.header && bench.window?.firstResponder === pane.editor, "the slide's end moved the keys")
        pane.closePressed()
        let out = try #require(view.stage.slide, "no slide as the file closed")
        #expect(!out.opening && out.moving && view.stage.pane === pane && bench.window?.firstResponder === terminal.terminal && resized.count() == 1 && view.stage.divider.isHidden, "the close did not slide with the keys in the terminal and its divider gone")
        out.finish()
        bench.layoutSubtreeIfNeeded()
        #expect(view.stage.pane == nil && pane.superview == nil && bench.bar.fileHeader == nil && resized.count() == 2 && terminal.frame.width == before.width, "the close ended at \(terminal.frame) after \(resized.count()) layouts")
    }

    /// A second open, or a close, during a slide puts it at its end at once and lands cleanly: one
    /// pane, the last file asked, standing with no slide of its own, its header the bar's; closing
    /// it mid-slide and opening it again leaves no half-open pane.
    @Test func anOpenOrACloseDuringASlideLandsCleanly() async throws {
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        let (bench, panel, view, file) = try await Self.slideReady(motion: true)
        let other = FilesPanelTests.root + "/b.ts"
        #expect(panel.openFile(FileName(file)))
        let first = try #require(view.stage.pane), opening = try #require(view.stage.slide)
        #expect(panel.openFile(FileName(other)))
        let second = try #require(view.stage.pane)
        #expect(second !== first && first.superview == nil && !opening.moving && view.stage.slide == nil, "the second open did not land")
        #expect(view.subviews.filter { $0 is FilePane } == [second] && bench.bar.fileHeader === second.header && first.layer?.animation(forKey: "slide") == nil, "a half-open pane stayed")
        second.closePressed()
        #expect(view.stage.slide?.opening == false && view.stage.pane === second, "the close during the slide did not slide out")
        #expect(panel.openFile(FileName(other)))
        let third = try #require(view.stage.pane)
        view.stage.slide?.finish()
        bench.layoutSubtreeIfNeeded()
        #expect(third !== second && second.superview == nil && view.subviews.filter { $0 is FilePane } == [third] && !third.isHidden && view.stage.slide == nil, "opening during the close left \(view.subviews.filter { $0 is FilePane })")
        #expect(third.layer?.animation(forKey: "slide") == nil && third.layer?.mask == nil && bench.bar.fileHeader === third.header && bench.window?.firstResponder === third.editor)
    }

    /// Another file opened over an open one takes its place in the same turn: no slide out or in,
    /// and the terminal beside them is never laid out, so its grid takes no resize; the keys are in
    /// the new text.
    @Test func anotherFileTakesAnOpenFilesPlaceWithNoSlideAndNoLayoutOfTheTerminal() async throws {
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        let (bench, panel, view, file) = try await Self.slideReady(motion: true)
        let terminal = try #require(bench.focused)
        #expect(panel.openFile(FileName(file)))
        view.stage.slide?.finish()
        bench.layoutSubtreeIfNeeded()
        let first = try #require(view.stage.pane), before = terminal.frame, place = first.frame
        let resized = Self.frameChanges(of: terminal.terminal), paneResized = Self.frameChanges(of: terminal)
        defer {
            NotificationCenter.default.removeObserver(resized.observer)
            NotificationCenter.default.removeObserver(paneResized.observer)
        }
        #expect(panel.openFile(FileName(FilesPanelTests.root + "/b.ts")))
        let second = try #require(view.stage.pane)
        #expect(second !== first && first.superview == nil && view.stage.slide == nil && second.layer?.animation(forKey: "slide") == nil && second.layer?.mask == nil, "the file that took the place slid")
        bench.layoutSubtreeIfNeeded()
        #expect(resized.count() == 0 && paneResized.count() == 0 && terminal.frame == before, "the terminal was laid out \(resized.count()) and \(paneResized.count()) times, from \(before) to \(terminal.frame)")
        #expect(second.frame == place && !view.stage.divider.isHidden && bench.bar.fileHeader === second.header && bench.window?.firstResponder === second.editor, "the new file at \(second.frame) is not where the old stood at \(place), with the keys")
    }

    /// The window resized while a file slides in: the terminal keeps the whole room, at its new
    /// width, and the pane stands at its new place over it; the slide's end lays them side by side.
    @Test func aResizeDuringASlideKeepsTheTerminalTheRoomAndThePaneItsPlace() async throws {
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        let (bench, panel, view, file) = try await Self.slideReady(motion: true)
        let terminal = try #require(bench.focused), before = terminal.frame
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(view.stage.pane), slide = try #require(view.stage.slide)
        bench.setFrameSize(NSSize(width: 1300, height: 600))
        bench.layoutSubtreeIfNeeded()
        let tree = try #require(view.stage.panel).frame
        #expect(view.stage.slide === slide && slide.moving && terminal.frame.width > before.width && pane.frame.minX < terminal.frame.maxX && pane.frame.maxX <= tree.minX && view.stage.divider.isHidden, "resized mid-slide the terminal is at \(terminal.frame), the pane at \(pane.frame), the tree at \(tree)")
        slide.finish()
        bench.layoutSubtreeIfNeeded()
        #expect(view.stage.slide == nil && terminal.frame.maxX <= pane.frame.minX && pane.frame.maxX <= tree.minX && !view.stage.divider.isHidden, "the slide ended with the terminal at \(terminal.frame), the pane at \(pane.frame)")
    }

    /// A tab that goes while its file slides in takes the slide with it: its end finds no tab and
    /// lays nothing out.
    @Test func aTabClosedDuringASlideEndsIt() async throws {
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        let (bench, panel, view, file) = try await Self.slideReady(motion: true)
        let terminal = try #require(bench.focused)
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(view.stage.pane), slide = try #require(view.stage.slide)
        bench.change { _ = $0.close(terminal.id) }
        #expect(view.superview == nil && bench.model.tabs.isEmpty, "the tab stayed")
        let layouts = bench.tabLayouts
        slide.finish()
        #expect(view.stage.slide == nil && !slide.moving && pane.layer?.animation(forKey: "slide") == nil && pane.layer?.mask == nil && bench.tabLayouts == layouts, "the slide outlived its tab")
    }

    /// Beside a chat, a file closed gives the chat's field the keys at once, as a terminal has
    /// them: nothing typed while the pane slides out lands in the closed file.
    @Test func aFileClosedBesideAChatGivesTheChatTheKeysAtOnce() async throws {
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        Self.twoFiles(runner)
        window.setContentSize(NSSize(width: 1276, height: 760))
        bench.windowSeen = { _ in true }
        Motion.shared.reduced = false
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(WorkbenchChatTests.chat(bench))
        bench.pressFiles()
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await RunnerTabTests.until(10) { panel.list.numberOfRows == 2 }, "the tree never listed its root")
        let view = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id] })
        #expect(panel.openFile(FileName(FilesPanelTests.root + "/a.ts")))
        let pane = try #require(view.stage.pane)
        view.stage.slide?.finish()
        #expect(window.firstResponder === pane.editor && !chat.holdsKeys, "the open file does not hold the keys")
        pane.closePressed()
        #expect(view.stage.slide?.opening == false && view.stage.pane === pane, "the close did not slide")
        #expect(chat.holdsKeys && bench.filePaneHoldingKeys == nil, "the keys stayed in the closing file: \(String(describing: window.firstResponder))")
    }

    /// Under Reduce Motion a file opens and closes at once: no slide, the terminal laid out once
    /// for each; so too where no one sees the window.
    @Test func underReduceMotionAFileOpensAndClosesWithoutMotion() async throws {
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        let (bench, panel, view, file) = try await Self.slideReady(motion: false)
        let terminal = try #require(bench.focused)
        let resized = Self.frameChanges(of: terminal.terminal)
        defer { NotificationCenter.default.removeObserver(resized.observer) }
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(view.stage.pane)
        bench.layoutSubtreeIfNeeded()
        #expect(view.stage.slide == nil && pane.layer?.animation(forKey: "slide") == nil && !view.stage.divider.isHidden && resized.count() == 1, "the file slid in under Reduce Motion")
        pane.closePressed()
        bench.layoutSubtreeIfNeeded()
        #expect(view.stage.slide == nil && view.stage.pane == nil && resized.count() == 2, "the file slid out under Reduce Motion")
        Motion.shared.reduced = false
        bench.windowSeen = { _ in false }
        #expect(panel.openFile(FileName(file)))
        #expect(view.stage.slide == nil && view.stage.pane != nil, "the file slid in a window no one sees")
    }

    /// A workbench with two files to open, its window taken as seen and motion as `motion` says:
    /// the caller puts ``Motion`` back.
    static func slideReady(motion: Bool) async throws -> (WorkbenchView, FilesPanel, TabView, String) {
        let door = try FakeRunnerDoor(person: "uday")
        twoFiles(door)
        let (shell, bench) = try FilesPanelTests.shell(door, width: 1180)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        bench.removeFromSuperview()
        window.contentView = bench
        windows.append(window)
        bench.setFrameSize(NSSize(width: 1180, height: 600))
        bench.windowSeen = { _ in true }
        Motion.shared.reduced = !motion
        _ = (shell, door)
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await RunnerTabTests.until(10) { panel.list.numberOfRows == 2 }, "the tree never listed its root")
        let view = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id] })
        return (bench, panel, view, FilesPanelTests.root + "/a.ts")
    }

    /// `door`'s workspace root holding a.ts and b.ts.
    static func twoFiles(_ door: FakeRunnerDoor) {
        let entry = { (name: String) in FileEntry(name: FileName(name), kind: .known(.file), target: .known(.none), size: 4, mtimeNanos: 0, mode: 0o100644) }
        door.setFolder(FilesPanelTests.root, [entry("a.ts"), entry("b.ts")])
        for name in ["a.ts", "b.ts"] { door.setFile(FilesPanelTests.root + "/" + name, Array("one\n".utf8)) }
    }

    /// How many times `view`'s frame changed from now on: each a layout its terminal grid follows.
    static func frameChanges(of view: NSView) -> (observer: NSObjectProtocol, count: @MainActor () -> Int) {
        let counted = Counted()
        view.postsFrameChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: nil) { _ in
            MainActor.assumeIsolated { counted.value += 1 }
        }
        return (observer, { counted.value })
    }

    @MainActor final class Counted {
        var value = 0
    }

    /// Every view under `view`, deepest last.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The one line's rule holds for the tree's line as for the pane's: narrow, its words keep their
    /// row and Try Again goes under them; wide, beside them.
    @Test func theTreesLineKeepsItsWordsWholeWithItsActionUnderThem() {
        func button(at width: Double) -> NSRect {
            let line = FilesLineView(look: .light)
            line.show(FilesLine(words: "Can't reach the files.", mark: .bad, action: .tryAgain), starting: false)
            line.frame = NSRect(x: 0, y: 0, width: width, height: line.height(for: width))
            line.layoutSubtreeIfNeeded()
            return line.button.frame
        }
        let narrow = button(at: 222), wide = button(at: 600)
        #expect(narrow.minY >= wide.minY + 12, "narrow, Try Again at \(narrow) is not a row under the words; wide, at \(wide)")
    }

    /// M26: ⌘S writes the pane's text whole against the digest read; the dot goes from the title
    /// and the row, and the pane follows again.
    @Test func aSaveWritesTheTextAndTheDotGoes() async throws {
        let (door, _, _, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("saved ", replacementRange: NSRange(location: 0, length: 0))
        pane.saveDocument(nil)
        #expect(await RunnerTabTests.until(10) { door.file(Self.path) == Array("saved one\n".utf8) && !pane.unsaved && panel.unsaved == nil },
                "the door holds \(door.file(Self.path).map { String(decoding: $0, as: UTF8.self) } ?? "nothing"), the pane \(!pane.unsaved ? "clean" : "unsaved")")
    }

    /// M27: ⌘S over a newer file writes nothing and brings up the sheet; Keep Mine then writes the
    /// pane's text against the version the sheet showed.
    @Test func aSaveOverANewerFileShowsTheSheetAndKeepMineWrites() async throws {
        let (door, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        door.setFile(Self.path, Array("theirs\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "Changed on the workspace while you typed." })
        pane.saveDocument(nil)
        #expect(await RunnerTabTests.until(10) { bench.sheetOffers == ["Cancel", "Keep Theirs", "Keep Mine"] }, "no sheet after a save over a newer file")
        #expect(door.file(Self.path) == Array("theirs\n".utf8), "the save wrote over the newer file")
        #expect(bench.pressSheet("Keep Mine"))
        #expect(await RunnerTabTests.until(10) { door.file(Self.path) == Array("mine one\n".utf8) && !pane.unsaved }, "Keep Mine did not write the pane's text")
    }

    /// A file deleted on the workspace with nothing typed says so over its last words, dimmed.
    @Test func aFileDeletedOnTheWorkspaceIsDimmed() async throws {
        let (door, _, _, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable } && pane.scroll.alphaValue == 1)
        door.removeFile(Self.path)
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "tide.ts was deleted on the workspace." }, "said: \(pane.noteWords ?? "nothing")")
        #expect(abs(Double(pane.scroll.alphaValue) - Look.dim) < 0.001, "a deleted file's words are drawn at \(pane.scroll.alphaValue)")
    }

    /// M29: a save refused for a full disk says so in the host's words; the dot stays.
    @Test func aSaveRefusedIsSaidAndTheDotStays() async throws {
        let (door, _, _, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        door.refuseNextSave(.noSpace, saying: "dock's disk is full (12 KB free). Nothing was changed.")
        pane.saveDocument(nil)
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "dock's disk is full (12 KB free). Nothing was changed." }, "said: \(pane.noteWords ?? "nothing")")
        #expect(pane.unsaved && panel.unsaved == FileName(Self.path) && door.file(Self.path) == Array("one\n".utf8))
        door.removeFile(Self.path)
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "tide.ts was deleted on the workspace while you typed." }, "a refusal's words hid a newer word on the file: \(pane.noteWords ?? "nothing")")
    }

    /// A save the connection lost before it reached the workspace says so, and names ⌘S to save
    /// again only while the keys are in the pane (``KeyHolder``), the one place its Save reaches: not
    /// while another view holds them, nor in a window that is not key; said again each time they
    /// come and go, and laid out again only when the words change. The pane is driven frame by
    /// frame, its window key.
    @Test func aLostSaveNamesCommandSOnlyWhileThePaneHoldsTheKeys() throws {
        let text = Array("one\n".utf8)
        var hash = SHA256()
        hash.update(text)
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let entry = FileEntry(name: "tide.ts", kind: .known(.file), target: .known(.none), size: Int64(text.count), mtimeNanos: 0, mode: 0o100644)
        let pane = FilePane(path: FileName(Self.path), entry: entry, workspace: "dock", look: .light, mono: try LabelFont(directory: LookTests.fonts), titles: try TitleFont(directory: LookTests.fonts))
        var sent: [Frame] = []
        pane.send = { sent += $0 }
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let other = NSTextField(frame: NSRect(x: 620, y: 20, width: 160, height: 22))
        pane.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        window.contentView?.addSubview(pane)
        window.contentView?.addSubview(other)
        func answerRead() throws {
            let id = try #require(sent.compactMap { if case let .filesRead(id, _, _, _) = $0 { id } else { nil } }.last, "no read was asked")
            _ = pane.takes(.filesData(id: id, version: "v1", bytes: text, eof: true, whole: true, digest: digest))
        }
        pane.open()
        try answerRead()
        try #require(pane.editor.isEditable, "the file never became whole")
        pane.editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        pane.saveDocument(nil)
        try #require(Self.writes(sent).count == 1, "⌘S wrote \(Self.writes(sent).count) times")
        pane.disconnected()
        sent = []
        pane.admitted()
        try answerRead()
        let lost = "Not saved: the connection to dock dropped before your save reached it.", again = lost + " ⌘S to save again."
        #expect(pane.noteWords == lost && pane.unsaved, "the lost save with the keys nowhere says \(pane.noteWords ?? "nothing")")
        try #require(window.makeFirstResponder(pane.editor))
        #expect(pane.noteWords == again, "with the keys in the pane it says \(pane.noteWords ?? "nothing")")
        try #require(window.makeFirstResponder(other))
        #expect(pane.noteWords == lost, "with a field holding the keys it says \(pane.noteWords ?? "nothing")")
        try #require(window.makeFirstResponder(pane.editor))
        window.key = false
        #expect(pane.noteWords == lost, "in a window that is not key it says \(pane.noteWords ?? "nothing")")
        window.key = true
        #expect(pane.noteWords == again, "the window key again, it says \(pane.noteWords ?? "nothing")")
        try #require(window.makeFirstResponder(other))
        pane.layoutSubtreeIfNeeded()
        let settled = !pane.needsLayout
        #expect(window.makeFirstResponder(nil) && settled && !pane.needsLayout && pane.noteWords == lost, "a key change that left its words as they were laid the pane out again")
    }

    /// The newest word wins the line, whichever way: a save's refusal after the file's own note
    /// replaces the note, as a newer note replaces a refusal.
    @Test func aSavesRefusalAfterTheFilesNoteReplacesIt() async throws {
        let (door, _, _, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        door.setFile(Self.path, Array("theirs\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "Changed on the workspace while you typed." })
        door.refuseNextSave(.noSpace, saying: "dock's disk is full (12 KB free). Nothing was changed.")
        pane.saveDocument(nil)
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "dock's disk is full (12 KB free). Nothing was changed." }, "the refusal did not replace the note: \(pane.noteWords ?? "nothing")")
    }

    /// Every frame the pane sends from now on, as it sends it.
    static func watchSends(_ pane: FilePane) -> () -> [Frame] {
        var sent: [Frame] = []
        let send = pane.send
        pane.send = { frames in
            sent += frames
            send(frames)
        }
        return { sent }
    }

    static func writes(_ frames: [Frame]) -> [Int32] {
        frames.compactMap { if case let .filesWrite(id, _, _, _, _) = $0 { id } else { nil } }
    }

    /// A 4 MB text, as lines.
    static let large = Array(String(repeating: "export const tide = \"" + String(repeating: "~", count: 90) + "\";\n", count: 40_000).utf8)

    /// B1: ⌘S while the view still takes the file a slice a turn refuses in words and writes
    /// nothing; the workspace's file stays whole, and the pane is typed in once the view holds it.
    @Test func aSaveWhileTheFileLoadsRefusesAndWritesNothing() async throws {
        let (door, _, _, _, pane) = try await Self.opened(Self.large)
        let sent = Self.watchSends(pane)
        #expect(await RunnerTabTests.until(20) { !pane.editor.string.isEmpty && !pane.editor.isEditable }, "the file was never seen loading")
        let shown = pane.editor.textStorage?.length ?? 0
        pane.saveDocument(nil)
        #expect(Self.writes(sent()).isEmpty && pane.noteWords == "tide.ts is still loading. Nothing was saved.", "⌘S with \(shown) units in the view: \(pane.noteWords ?? "nothing said")")
        #expect(await RunnerTabTests.until(30) { pane.editor.isEditable }, "the file was never whole")
        #expect(door.file(Self.path) == Self.large && pane.editor.string.utf8.count == Self.large.count && !pane.unsaved)
    }

    /// B2: a change on the workspace while the view still takes the file is read once it holds it
    /// all: the view never shows the old text over the new base.
    @Test func aChangeWhileTheFileLoadsIsReadOnceTheViewHoldsIt() async throws {
        let (door, _, _, _, pane) = try await Self.opened(Self.large)
        #expect(await RunnerTabTests.until(20) { !pane.editor.string.isEmpty && !pane.editor.isEditable }, "the file was never seen loading")
        door.setFile(Self.path, Array("short\n".utf8))
        #expect(await RunnerTabTests.until(30) { pane.editor.string == "short\n" && pane.editor.isEditable && !pane.unsaved },
                "the view holds \(pane.editor.textStorage?.length ?? 0) units, the file 6 bytes; clean \(!pane.unsaved)")
    }

    /// The one check every write passes, proven by breaking the slicing: a view that lost a slice is
    /// never typed in, says so, and its save writes nothing.
    @Test func aViewThatLosesASliceIsNeverTypedInOrSaved() async throws {
        let text = Array(String(repeating: "a line of tide.ts\n", count: 8000).utf8)
        let (door, _, _, _, pane) = try await Self.opened(text)
        pane.losesSlice = 2
        let sent = Self.watchSends(pane)
        let words = OpenFile.notShownWhole("tide.ts")
        #expect(await RunnerTabTests.until(20) { pane.noteWords == words }, "said: \(pane.noteWords ?? "nothing")")
        #expect(!pane.editor.isEditable)
        pane.saveDocument(nil)
        #expect(Self.writes(sent()).isEmpty && pane.noteWords == words && door.file(Self.path) == text)
    }

    /// M1: ⌘S while a save is under way starts no second upload; once the first is answered the
    /// text then held is saved against the new base, and nothing is said as changed on the workspace.
    @Test func aSecondSaveIsSavedOnceTheFirstIsAnswered() async throws {
        let (door, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let sent = Self.watchSends(pane)
        pane.editor.insertText("x", replacementRange: NSRange(location: 4, length: 0))
        pane.saveDocument(nil)
        pane.editor.insertText("y", replacementRange: NSRange(location: 5, length: 0))
        pane.saveDocument(nil)
        #expect(Self.writes(sent()).count == 1, "a second upload began while the first was under way")
        #expect(await RunnerTabTests.until(10) { door.file(Self.path) == Array("one\nxy".utf8) && !pane.unsaved }, "the door holds \(door.file(Self.path).map { String(decoding: $0, as: UTF8.self) } ?? "nothing")")
        #expect(Self.writes(sent()).count == 2 && pane.noteWords == nil && bench.sheetOffers.isEmpty)
    }

    /// M1: an upload given up is cancelled on the wire, so the host lets go of the file at once: by
    /// a close, and by Keep Mine replacing a save under way.
    @Test func anUploadGivenUpIsCancelledOnTheWire() async throws {
        let (_, _, _, _, closing) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { closing.editor.isEditable })
        let closed = Self.watchSends(closing)
        closing.editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        closing.saveDocument(nil)
        let id = try #require(Self.writes(closed()).first)
        closing.finishClosing()
        #expect(closed().contains(.putCancel(id: id)), "the close sent \(closed().suffix(3))")
        let (door, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        door.setFile(Self.path, Array("theirs\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.theirs != nil })
        let sent = Self.watchSends(pane)
        pane.saveDocument(nil)
        let first = try #require(Self.writes(sent()).first)
        pane.keepMine(against: try #require(pane.theirs))
        let cancel = try #require(sent().firstIndex(of: .putCancel(id: first)), "Keep Mine did not cancel the save under way")
        #expect(Self.writes(Array(sent()[cancel...])).count == 1)
        #expect(await RunnerTabTests.until(10) { door.file(Self.path) == Array("mine one\n".utf8) && !pane.unsaved } && bench.sheetOffers.isEmpty)
    }

    /// M2: a file that grows past 20 MB while open keeps the person's text, says it can no longer
    /// be shown or saved here, and ⌘S says the same and writes nothing.
    @Test func aFileGrownPastTheLimitKeepsTypedTextAndSaysSo() async throws {
        let (door, _, _, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        let sent = Self.watchSends(pane)
        door.setFile(Self.path, [UInt8](repeating: 0x61, count: Int(OpenFile.limit) + 10))
        let words = OpenFile.tooLargeNow("tide.ts")
        #expect(await RunnerTabTests.until(30) { pane.noteWords == words }, "said: \(pane.noteWords ?? "nothing")")
        #expect(pane.editor.string == "mine one\n" && pane.unsaved)
        pane.saveDocument(nil)
        #expect(Self.writes(sent()).isEmpty && pane.noteWords == words)
    }

    /// How a quit question about unsaved text ends.
    enum QuitEnd: String, CaseIterable {
        case cancel, discard, saved, conflict, refused, notConnected
    }

    /// M3: quitting with unsaved text answers AppKit's deferred terminate on every path: no on
    /// Cancel and on a save that does not land; no then a terminate asked again on Discard and once
    /// saved.
    @Test(arguments: QuitEnd.allCases)
    func aQuitQuestionAnswersTheDeferredTerminate(_ end: QuitEnd) async throws {
        let (door, shell, _, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        var replies: [Bool] = [], again = 0
        shell.answerTerminate = { replies.append($0) }
        shell.terminateAgain = { again += 1 }
        pane.editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        switch end {
        case .conflict:
            door.setFile(Self.path, Array("theirs\n".utf8))
            #expect(await RunnerTabTests.until(10) { pane.noteWords == "Changed on the workspace while you typed." })
        case .refused: door.refuseNextSave(.noSpace, saying: "dock's disk is full. Nothing was changed.")
        case .notConnected:
            pane.disconnected()
        default: break
        }
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater)
        let window = try #require(pane.window)
        #expect(await RunnerTabTests.until(5) { window.attachedSheet != nil }, "no question was asked")
        let sheet = try #require(window.attachedSheet)
        let answer: NSApplication.ModalResponse = switch end {
        case .cancel: .alertThirdButtonReturn
        case .discard: .alertSecondButtonReturn
        default: .alertFirstButtonReturn
        }
        window.endSheet(sheet, returnCode: answer)
        let leaves = end == .discard || end == .saved
        #expect(await RunnerTabTests.until(10) { replies == [false] && again == (leaves ? 1 : 0) }, "\(end): replied \(replies), asked again \(again) times")
        window.attachedSheet.map { window.endSheet($0) }
    }

    /// The dot goes when a save's answer is the text the view holds, though the keys typed since
    /// were decided by length alone.
    @Test func theDotGoesWhenASavesAnswerIsTheTextShown() async throws {
        let (door, _, _, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("x", replacementRange: NSRange(location: 4, length: 0))
        pane.saveDocument(nil)
        pane.editor.insertText("y", replacementRange: NSRange(location: 5, length: 0))
        pane.editor.setSelectedRange(NSRange(location: 6, length: 0))
        pane.editor.deleteBackward(nil)
        #expect(await RunnerTabTests.until(10) { door.file(Self.path) == Array("one\nx".utf8) && !pane.unsaved && panel.unsaved == nil }, "the dot stayed over the text saved")
    }

    /// "Updated just now" is not said beside unsaved text, and goes after its three seconds.
    @Test func updatedJustNowIsSaidOnlyOfACleanPaneAndOnlyForThreeSeconds() async throws {
        let (door, _, _, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        door.setFile(Self.path, Array("two\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.string == "two\n" && pane.statusWords == "Updated just now" })
        pane.editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        #expect(pane.statusWords.isEmpty, "\"Updated just now\" stood beside unsaved text")
        pane.editor.undoManager?.undo()
        #expect(await RunnerTabTests.until(5) { !pane.unsaved && pane.statusWords.isEmpty }, "the status stayed past its three seconds: \(pane.statusWords)")
    }

    /// Keep Theirs and Discard Mine are the person's choice: ⌘Z brings their text back, unsaved.
    @Test func discardMineCanBeUndone() async throws {
        let (door, _, _, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        door.setFile(Self.path, Array("theirs\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "Changed on the workspace while you typed." })
        pane.discardPressed()
        #expect(pane.editor.string == "theirs\n" && !pane.unsaved)
        pane.editor.undoManager?.undo()
        #expect(await RunnerTabTests.until(5) { pane.editor.string == "mine one\n" && pane.unsaved }, "⌘Z after Discard Mine: \(pane.editor.string.debugDescription), \(!pane.unsaved ? "clean" : "unsaved")")
        pane.editor.undoManager?.redo()
        #expect(await RunnerTabTests.until(5) { pane.editor.string == "theirs\n" && !pane.unsaved }, "⌘⇧Z: \(pane.editor.string.debugDescription)")
    }

    /// The text view's own undo reaches the model as a key does: typing undone is clean again, the
    /// dot gone.
    @Test func anUndoneKeyIsCleanAgain() async throws {
        let (_, _, _, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        #expect(pane.unsaved && panel.unsaved != nil)
        pane.editor.undoManager?.undo()
        #expect(await RunnerTabTests.until(5) { pane.editor.string == "one\n" && !pane.unsaved && panel.unsaved == nil }, "after ⌘Z: \(pane.editor.string.debugDescription), \(!pane.unsaved ? "clean" : "unsaved")")
    }

    /// N1: an undo or redo the text view tells no delegate of is decided before any answer enters:
    /// redone typing met in the same turn by the workspace's newer text is unsaved, and only says
    /// the file changed, never replaced.
    @Test func aRedoMetByAnAnswerInTheSameTurnIsNeverReplaced() async throws {
        let (_, _, _, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let sent = Self.watchSends(pane)
        pane.editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        pane.editor.undoManager?.undo()
        #expect(await RunnerTabTests.until(5) { pane.editor.string == "one\n" && !pane.unsaved })
        _ = pane.takes(.filesChanged(paths: [FileName(Self.path)]))
        let id = try #require(sent().compactMap { if case let .filesRead(id, _, _, _) = $0 { id } else { nil } }.last, "no follow read was asked")
        pane.editor.undoManager?.redo()
        let theirs = Array("theirs\n".utf8)
        var hash = SHA256()
        hash.update(theirs)
        _ = pane.takes(.filesData(id: id, version: "v9", bytes: theirs, eof: true, whole: true, digest: hash.finalize().map { String(format: "%02x", $0) }.joined()))
        #expect(pane.editor.string == "mine one\n" && pane.unsaved && pane.noteWords == "Changed on the workspace while you typed.", "the redone typing became \(pane.editor.string.debugDescription), \(!pane.unsaved ? "clean" : "unsaved")")
    }

    /// Closing the tab reads the pane's text as unsaved through its one door: a redo the text view
    /// told no delegate of, then the tab closed in the same turn, asks first.
    @Test func closingATabAfterAnUnreportedRedoAsks() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        pane.editor.undoManager?.undo()
        #expect(await RunnerTabTests.until(5) { pane.editor.string == "one\n" && !pane.unsaved })
        let window = try #require(pane.window)
        pane.editor.undoManager?.redo()
        bench.closeTab(nil)
        #expect(window.attachedSheet != nil, "the tab closed over redone, unsaved text without asking")
        #expect(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane } === pane)
        window.attachedSheet.map { window.endSheet($0, returnCode: .alertThirdButtonReturn) }
    }

    /// What the drive reads of the pane while it times a load costs nothing in the file's size:
    /// two thousand reads with a 4 MB file open and the caret at its end take far less than one
    /// pass over the text would take each.
    @Test func theDrivesViewOfThePaneCostsNothingInTheFilesSize() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Self.large)
        #expect(await RunnerTabTests.until(30) { pane.editor.isEditable })
        pane.editor.setSelectedRange(NSRange(location: (pane.editor.string as NSString).length, length: 0))
        let clock = ContinuousClock(), began = clock.now
        for _ in 0 ..< 2000 {
            _ = try #require(bench.filePaneShown)
        }
        let took = clock.now - began
        #expect(took < .milliseconds(200), "2,000 reads took \(took): something in them walks the file")
    }

    /// The line gone to is on one band of the chosen tile, as wide as the text and on in the gutter,
    /// drawn the same in both: off the plain surface the lines around it are on, neutral, with no
    /// accent pixel where the gutter's old bar was.
    static func theBandSaysTheLine(_ pane: FilePane) throws {
        let numbers = pane.lineNumbers, editor = pane.editor
        let shown = numbers.rows.first(where: \.at), drawn = numbers.band
        let row = try #require(shown)
        let band = try #require(drawn)
        #expect(abs(Double(band.width) - Double(editor.bounds.width)) < 0.5 && abs(Double(band.height) - row.height) < 0.5, "the band is \(band), the line's row \(row)")
        let scale = 2.0, text = try FilesChangeTests.drawn(editor, scale: scale), gutter = try FilesChangeTests.drawn(numbers, scale: scale)
        let x = Double(editor.bounds.width) - 6
        let on = try FilesChangeTests.colour(text, x, Double(band.midY), scale), off = try FilesChangeTests.colour(text, x, Double(band.midY) - row.height, scale)
        let edge = try FilesChangeTests.colour(gutter, 1, row.y + row.height / 2, scale)
        let neutral = { (colour: [Double]) in (colour.max() ?? 0) - (colour.min() ?? 0) < 0.04 }
        #expect(FilesChangeTests.apart(on, off) > 0.05 && neutral(on), "the line's band at its end is \(on), the line above \(off)")
        #expect(FilesChangeTests.apart(edge, on) < 0.03 && neutral(edge), "the gutter's edge on the line is \(edge), the band \(on)")
    }

    /// M17, M18: a ⌘-click on a compiler's line in the workspace's terminal is looked for on the
    /// workspace and opened in the tab's file pane at its line, the caret there and the line on a
    /// band of the chosen tile across the gutter and the text, no accent pixel in the gutter, the
    /// files panel never shown; a path that is not there, or a folder, is said
    /// in the terminal's own card, and nothing opens; a find from before the person opened a file
    /// never closes or questions it.
    @Test func aCommandClickOnATerminalPathOpensTheFileAtItsLine() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        door.hold("uday-dock-1")
        door.setFolder(FilesPanelTests.root, [FileEntry(name: "src", kind: .known(.folder), target: .known(.none), size: 0, mtimeNanos: 0, mode: 0o040755)])
        door.setFolder(FilesPanelTests.root + "/src", [])
        let text = (1 ... 60).map { "let line\($0) = \($0)" }.joined(separator: "\n") + "\n"
        door.setFile(FilesPanelTests.root + "/src/App.java", Array(text.utf8))
        let (_, bench) = try FilesPanelTests.shell(door)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        bench.removeFromSuperview()
        window.contentView = bench
        Self.windows.append(window)
        let terminal = try #require(bench.focused)
        #expect(await RunnerTabTests.until(10) { terminal.status.says == nil }, "the terminal never attached: \(terminal.status.says ?? "")")
        bench.openTerminalPath(in: "src/App.java:42: error: ';' expected", at: 3, from: terminal)
        let pane = { bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane } }
        #expect(await RunnerTabTests.until(10) { pane()?.editor.isEditable == true }, "the file never opened")
        var opened = try #require(pane())
        bench.layoutSubtreeIfNeeded()
        let line42 = (text as NSString).range(of: "let line42 =").location
        #expect(opened.editor.selectedRange().location == line42, "the caret is at \(opened.editor.selectedRange().location), line 42 at \(line42)")
        #expect(opened.lineNumbers.rows.contains { $0.number == 42 && $0.at }, "line 42 is not on the band: \(opened.lineNumbers.rows.filter(\.at))")
        try Self.theBandSaysTheLine(opened)
        #expect(opened.caretLine == 42 && opened.atLine == 42)
        opened.editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        #expect(opened.caretLine == 61, "the caret at the end is on line \(opened.caretLine)")
        opened.editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(opened.caretLine == 1)
        #expect(!bench.filesPanelShown, "the files panel was shown")
        let panel = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.panel })
        func entry(_ name: String) -> FileEntry {
            FileEntry(name: FileName(Array(name.utf8)), kind: .known(.file), target: .known(.none), size: 0, mtimeNanos: 0, mode: 0o100644)
        }
        let app = FileName(FilesPanelTests.root + "/src/App.java"), mine = FileName(FilesPanelTests.root + "/src/Mine.java")
        door.setFile(FilesPanelTests.root + "/src/B.java", Array("b\n".utf8))
        door.setFile(mine.shown, Array("mine\n".utf8))
        bench.openTerminalPath(in: "src/B.java:1: error: class B is public", at: 3, from: terminal)
        panel.onOpenFile(mine, entry("Mine.java"))
        #expect(pane()?.path == mine, "the file opened from the tree is not in the pane")
        #expect(await RunnerTabTests.until(10) { pane()?.editor.string == "mine\n" }, "Mine.java was never read")
        #expect(pane()?.path == mine, "a find from before the person opened a file closed it")
        bench.openTerminalPath(in: "src/Gone.java:3: error: cannot find symbol", at: 3, from: terminal)
        #expect(await RunnerTabTests.until(10) { terminal.status.says == "No file at src/Gone.java in dock." }, "a click as the connection came back was never said: \(terminal.status.says ?? "nothing")")
        #expect(pane()?.path == mine)
        panel.onOpenFile(app, entry("App.java"))
        #expect(await RunnerTabTests.until(10) { pane()?.path == app && pane()?.editor.isEditable == true }, "App.java did not open again from the tree")
        opened = try #require(pane())
        opened.editor.insertText("// mine\n", replacementRange: NSRange(location: 0, length: 0))
        #expect(opened.unsaved)
        bench.openTerminalPath(in: "  ./src/App.java:3:1  error  'x' is never used", at: 4, from: terminal)
        #expect(await RunnerTabTests.until(10) { opened.caretLine == 3 }, "the open file's caret did not move: line \(opened.caretLine)")
        #expect(pane() === opened && window.attachedSheet == nil && opened.unsaved && opened.editor.string.hasPrefix("// mine\n"), "the open file, named with ./, was taken for another")
        bench.openTerminalPath(in: "ls ./src", at: 5, from: terminal)
        #expect(await RunnerTabTests.until(10) { terminal.status.says == "./src is a folder." }, "said: \(terminal.status.says ?? "nothing")")
        #expect(pane() === opened && window.attachedSheet == nil && opened.unsaved, "a folder found was opened in the pane")
        bench.openTerminalPath(in: "src/Gone.java:3: error: cannot find symbol", at: 3, from: terminal)
        #expect(await RunnerTabTests.until(10) { terminal.status.says == "No file at src/Gone.java in dock." }, "said: \(terminal.status.says ?? "nothing")")
        #expect(pane()?.path == FileName(FilesPanelTests.root + "/src/App.java"))
        bench.openTerminalPath(in: "src/Mine.java:1: error: class Mine is public", at: 3, from: terminal)
        #expect(await RunnerTabTests.until(5) { window.attachedSheet != nil }, "a find over unsaved text asked nothing")
        bench.openTerminalPath(in: "src/Lost.java:3: error: cannot find symbol", at: 3, from: terminal)
        window.attachedSheet.map { window.endSheet($0, returnCode: .alertSecondButtonReturn) }
        #expect(await RunnerTabTests.until(10) { pane()?.path == mine }, "Discard did not open the file the question was for")
        #expect(await RunnerTabTests.until(10) { terminal.status.says == "No file at src/Lost.java in dock." },
                "the click made while the question was up was given up by its answer: \(terminal.status.says ?? "nothing")")
    }

    /// The terminal's card hides a told sentence by its telling, not by its words: the same
    /// sentence told again keeps its own ten seconds.
    @Test func aToldSentenceKeepsItsOwnTime() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        door.hold("uday-dock-1")
        let (_, bench) = try FilesPanelTests.shell(door)
        let terminal = try #require(bench.focused)
        #expect(await RunnerTabTests.until(10) { terminal.status.says == nil }, "the terminal never attached: \(terminal.status.says ?? "")")
        let turnstile = Turnstile()
        terminal.toldWait = { _ in await turnstile.wait() }
        #expect(terminal.tell("No file at a.ts in dock."))
        #expect(await RunnerTabTests.until(5) { turnstile.waiting == 1 })
        #expect(terminal.tell("No file at a.ts in dock."))
        #expect(await RunnerTabTests.until(5) { turnstile.waiting == 2 })
        turnstile.letOne()
        await turnstile.passed(1)
        #expect(terminal.status.says == "No file at a.ts in dock.", "the first telling's time hid the second")
        turnstile.letOne()
        #expect(await RunnerTabTests.until(5) { terminal.status.says == nil }, "the second telling's time did not hide it")
    }

    /// A shell that reports a folder on another host than it first did (the person went to another
    /// machine from the workspace) is that machine's: its folder is unreported and no path in its
    /// output is a link.
    @Test func aTerminalOnAnotherMachineOffersNoPathLinks() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        door.hold("uday-dock-1")
        let (_, bench) = try FilesPanelTests.shell(door)
        let terminal = try #require(bench.focused)
        #expect(await RunnerTabTests.until(10) { terminal.status.says == nil }, "the terminal never attached: \(terminal.status.says ?? "")")
        let session = try #require(bench.model.panes[terminal.id]?.session)
        let line = "src/App.java:3: error"
        door.print(session, "\u{1B}]7;file://dock/home/dev/workspace/api\u{07}")
        #expect(await RunnerTabTests.until(10) { bench.model.panes[terminal.id]?.reportedFolder == "file://dock/home/dev/workspace/api" })
        #expect(terminal.terminal.linkIn(line, 3) == 0 ..< 14, "the workspace's own output offers no link")
        door.print(session, "\u{1B}]7;file://build-box/srv/app\u{07}")
        #expect(await RunnerTabTests.until(10) { bench.model.panes[terminal.id]?.reportedFolder == "file://build-box/srv/app" })
        #expect(terminal.terminal.linkIn(line, 3) == nil, "another machine's output offered a link")
    }

    static let megabyte: [UInt8] = {
        let line = "export const tide = { at: 42, height: 1.25 };\n"
        return Array(String(repeating: line, count: 1_000_000 / line.utf8.count).utf8)
    }()

    /// A key that changes the text's length never hands the view's whole text to a consumer to
    /// walk: twenty keys in a 1 MB file, not one read through `wholeText`, the pane's one way to
    /// it (`theWholeTextIsReadOnlyThroughItsOneAccessor`). The cost the drive's key figure stops
    /// gating below 32 ms.
    @Test func aKeyNeverReadsTheWholeText() async throws {
        let (_, _, _, _, pane) = try await Self.opened(Self.megabyte)
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let before = pane.wholeTextReads
        for index in 0 ..< 20 {
            pane.editor.insertText("x\(index)", replacementRange: NSRange(location: 0, length: 0))
        }
        #expect(await RunnerTabTests.until(5) { pane.unsaved })
        #expect(pane.wholeTextReads == before, "\(pane.wholeTextReads - before) whole-text reads for 20 keys")
    }

    /// A 1 MB file loads with TextKit laying out a few screenfuls, whatever the file's size: the
    /// text-layout fragments made (through the layout manager's delegate) are at most four
    /// screenfuls of lines and one a slice, and the viewport is laid out at most once a slice placed
    /// and the pane's few on opening. A slice that lays out the document, or the viewport again,
    /// fails it. The cost the drive's load figure stops gating below 32 ms.
    @Test func aSliceIsLaidOutOnce() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Self.megabyte)
        let counter = TextKitCounter(pane.editor)
        #expect(await RunnerTabTests.until(10) {
            bench.layoutSubtreeIfNeeded()
            return pane.editor.isEditable
        })
        let font = try #require(pane.editor.font)
        let screenful = Int((Double(pane.scroll.contentView.bounds.height) / Double(NSLayoutManager().defaultLineHeight(for: font))).rounded(.up))
        #expect(pane.slicesTaken > 20 && counter.fragments > 0 && counter.fragments <= 4 * screenful + pane.slicesTaken,
                "\(counter.fragments) fragments laid out for \(pane.slicesTaken) slices, a screenful \(screenful) lines")
        #expect(counter.viewportLayouts > 0 && counter.viewportLayouts <= pane.slicesTaken + 4, "\(counter.viewportLayouts) viewport layouts for \(pane.slicesTaken) slices")
    }

    /// Half of a character (a lone surrogate) is never saved as U+FFFD: the save says where it is
    /// and writes nothing.
    @Test func halfACharacterIsNeverSavedAsAnother() async throws {
        #expect(FilePane.loneSurrogateLine(NSString(characters: [0x61, 0x0A, 0xD83D, 0x61], length: 4)) == 2)
        #expect(FilePane.loneSurrogateLine(NSString(characters: [0x61, 0xD83D, 0xDE00, 0x0A, 0xDE00], length: 5)) == 2)
        #expect(FilePane.loneSurrogateLine(NSString(characters: [0x61, 0xD83D, 0xDE00], length: 3)) == nil)
        let (door, _, _, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let sent = Self.watchSends(pane)
        let storage = try #require(pane.editor.textStorage)
        CFStringInsert(storage.mutableString as CFMutableString, 0, NSString(characters: [0xD83D], length: 1) as CFString)
        try #require(FilePane.loneSurrogateLine(storage.mutableString) == 1, "the storage did not keep half a character")
        pane.saveDocument(nil)
        #expect(Self.writes(sent()).isEmpty && pane.noteWords == "Line 1 holds half of a character, which can't be saved as text. Nothing was saved." && door.file(Self.path) == Array("one\n".utf8))
    }

    /// The sheet's three actions stand level: all outlined, Keep Mine in the error ink, none filled,
    /// and ⏎ chooses none.
    @Test func theSheetsActionsAreAllOutlined() throws {
        let fonts = try LabelFont(directory: LookTests.fonts), titles = try TitleFont(directory: LookTests.fonts)
        for deleted in [false, true] {
            let sheet = ConflictSheet(name: "tide.ts", theirs: "theirs\n", theirsRead: Date(), yours: "mine\n", deleted: deleted, look: .light, mono: fonts, titleFont: titles)
            #expect(sheet.buttons.map(\.kind) == [.secondary, .secondary, .destructiveQuiet] && sheet.buttons.allSatisfy { $0.keyEquivalent.isEmpty && !$0.isDefault })
        }
        let again = ConflictSheet(name: "tide.ts", theirs: "B\n", theirsRead: Date(), yours: "mine\n", deleted: false, again: true, look: .light, mono: fonts, titleFont: titles)
        #expect(again.headingWords == "tide.ts changed again on the workspace")
    }

    static func image(_ width: Int, _ height: Int, as type: NSBitmapImageRep.FileType = .png) throws -> [UInt8] {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return Array(try #require(bitmap.representation(using: type, properties: [:])))
    }

    /// An image file is drawn where the text would be, under one quiet line of its kind, pixels and
    /// bytes; it takes the pane's keys, and ⌘+ says its zoom; a new look costs no read and no
    /// decode; right to left the line mirrors and the picture does not; closed, it holds nothing.
    @Test func anImageFileIsDrawnUnderItsLine() async throws {
        let bytes = try Self.image(300, 100)
        let (_, _, bench, _, pane) = try await Self.opened(bytes)
        let line = "PNG · 300 × 100 · \(OpenFile.amount(Int64(bytes.count)))"
        #expect(await RunnerTabTests.until(10) { pane.factsWords == line }, "the line says \(pane.factsWords ?? "nothing")")
        #expect(pane.image.isDrawn && !pane.image.isHidden && pane.scroll.isHidden && pane.sentenceWords == nil && !pane.editor.isEditable && !pane.unsaved)
        #expect(pane.keyView === pane.image)
        let sent = Self.watchSends(pane)
        pane.look = .dark
        bench.layoutSubtreeIfNeeded()
        #expect(pane.image.look == .dark && pane.image.decodes == 0 && pane.image.isDrawn && sent().isEmpty, "a new look read or decoded the image again")
        let leftToRight = pane.image.shown
        #expect(pane.facts.alignment == .left && Double(pane.facts.frame.minX) == Look.Space.m && pane.facts.font == .interface(.small))
        pane.userInterfaceLayoutDirection = .rightToLeft
        pane.needsLayout = true
        pane.layoutSubtreeIfNeeded()
        #expect(pane.image.shown == leftToRight && pane.image.userInterfaceLayoutDirection == .leftToRight)
        #expect(pane.facts.alignment == .right && Double(pane.bounds.width - pane.facts.frame.maxX) == Look.Space.m, "right to left, the line did not mirror")
        pane.image.increaseFontSize(nil)
        #expect(pane.factsWords == line + " · 200%", "zoomed, the line says \(pane.factsWords ?? "nothing")")
        pane.image.resetFontSize(nil)
        #expect(pane.factsWords == line)
        pane.finishClosing()
        #expect(!pane.image.isDrawn && pane.image.source == nil, "a closed pane held its image")
    }

    /// The file replaced while open: another image is drawn in its place, bytes cut short are the
    /// sentence and never an empty pane, the whole file again is drawn again, text is text, and a
    /// deleted image says so and stays, dimmed.
    @Test func anOpenImageFollowsItsFile() async throws {
        let (door, _, _, _, pane) = try await Self.opened(try Self.image(300, 100))
        #expect(await RunnerTabTests.until(10) { pane.factsWords?.hasPrefix("PNG · 300 × 100") == true })
        func replace(_ bytes: [UInt8]) {
            door.setFile(Self.path, bytes)
        }
        let photo = try Self.image(64, 48, as: .jpeg)
        replace(photo)
        #expect(await RunnerTabTests.until(10) { pane.factsWords == "JPEG · 64 × 48 · \(OpenFile.amount(Int64(photo.count)))" }, "the line says \(pane.factsWords ?? "nothing")")
        replace(Array(photo.prefix(photo.count / 2)))
        #expect(await RunnerTabTests.until(10) { pane.sentenceWords == "tide.ts isn't text: a JPEG image, \(OpenFile.amount(Int64(photo.count / 2))). Sail could not draw it." }, "the pane says \(pane.sentenceWords ?? "nothing")")
        #expect(pane.image.isHidden && !pane.image.isDrawn && pane.factsWords == nil && pane.keyView === pane.editor)
        replace(photo)
        #expect(await RunnerTabTests.until(10) { pane.factsWords?.hasPrefix("JPEG · 64 × 48") == true && pane.sentenceWords == nil && pane.image.isDrawn })
        door.removeFile(Self.path)
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "tide.ts was deleted on the workspace." })
        #expect(pane.image.isDrawn && Double(pane.image.alphaValue) == Look.dim)
        replace(Array("now text\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.string == "now text\n" && pane.editor.isEditable && pane.image.isHidden && pane.factsWords == nil })
    }

    /// An image over one read's 20 MiB is read on by offset through the real door. A read that
    /// takes under 300 ms never says a word; past it the line says how far it is, by the injected
    /// clock; whole, it is drawn under its line.
    @Test func anImageOverOneReadIsReadOnAndSaysHowFar() async throws {
        let bytes = try Self.image(2800, 2600, as: .bmp)
        try #require(Int64(bytes.count) > OpenFile.limit && Int64(bytes.count) < 2 * OpenFile.limit, "the fixture is \(bytes.count) bytes")
        let (_, _, _, _, pane) = try await Self.opened(bytes)
        var now = 100.0, held: Frame?
        pane.clock = { now }
        let send = pane.send
        pane.send = { frames in
            held = frames.first { if case let .filesRead(_, _, offset, _) = $0 { offset > 0 } else { false } } ?? held
            send(frames.filter { if case let .filesRead(_, _, offset, _) = $0 { offset == 0 } else { true } })
        }
        #expect(await RunnerTabTests.until(20) { held != nil }, "no second read was asked")
        guard case let .filesRead(_, path, offset, length) = held else { return }
        #expect(path == FileName(Self.path) && offset == OpenFile.limit && length == OpenFile.limit + 1)
        #expect(pane.factsWords == nil && pane.sentenceWords == nil && !pane.image.isDrawn, "a read that took no time said \(pane.factsWords ?? pane.sentenceWords ?? "nothing")")
        now += Look.Timing.dropQuiet - 0.001
        _ = pane.takes(.filesTick)
        #expect(pane.factsWords == nil, "words before 300 ms: \(pane.factsWords ?? "")")
        now += 0.001
        _ = pane.takes(.filesTick)
        #expect(pane.factsWords == "Reading tide.ts · 20 MB of \(OpenFile.amount(Int64(bytes.count)))", "past 300 ms the line says \(pane.factsWords ?? "nothing")")
        send(held.map { [$0] } ?? [])
        let line = "BMP · 2800 × 2600 · \(OpenFile.amount(Int64(bytes.count)))"
        #expect(await RunnerTabTests.until(20) { pane.factsWords == line && pane.image.isDrawn }, "the line says \(pane.factsWords ?? pane.sentenceWords ?? "nothing")")
    }

    /// An image's read that ends short of the file's end and of one read's limit (a host that
    /// stops early) ends in the sentence, never a pane left as it was; the next whole read is drawn.
    @Test func anImageReadThatEndsShortIsTheSentence() async throws {
        let whole = try Self.image(300, 100)
        let (door, _, _, _, pane) = try await Self.opened(whole)
        #expect(await RunnerTabTests.until(10) { pane.image.isDrawn })
        let send = pane.send
        pane.send = { frames in
            send(frames.map { if case let .filesRead(id, path, offset, _) = $0 { .filesRead(id: id, path: path, offset: offset, length: 64) } else { $0 } })
        }
        door.setFile(Self.path, try Self.image(200, 100))
        #expect(await RunnerTabTests.until(10) { pane.sentenceWords?.hasPrefix("tide.ts isn't text: a PNG image, ") == true }, "the pane says \(pane.sentenceWords ?? pane.factsWords ?? "nothing")")
        #expect(pane.sentenceWords?.hasSuffix(". Sail could not draw it.") == true && pane.image.isHidden && !pane.image.isDrawn)
        pane.send = send
        door.setFile(Self.path, whole)
        #expect(await RunnerTabTests.until(10) { pane.image.isDrawn && pane.sentenceWords == nil }, "the whole file again was not drawn")
    }

    /// Past 64 MB an image is one sentence that says "images", and nothing more of it is read.
    @Test func anImageOverTheBytesCeilingIsASentence() async throws {
        let bytes = try Self.image(8, 8) + [UInt8](repeating: 0, count: Int(ImageKind.mostBytes))
        let (_, _, _, _, pane) = try await Self.opened(bytes)
        let sent = Self.watchSends(pane)
        #expect(await RunnerTabTests.until(20) { pane.sentenceWords == "tide.ts is 64 MB. Sail shows images up to 64 MB." }, "the pane says \(pane.sentenceWords ?? pane.factsWords ?? "nothing")")
        #expect(pane.image.isHidden && pane.factsWords == nil && !sent().contains { if case .filesRead = $0 { true } else { false } }, "an image over the ceiling was read on")
    }

    /// A real PNG of 11,600 × 11,400 grey pixels: a few hundred kilobytes that say 132 megapixels.
    static func pastThePixelCeiling() throws -> [UInt8] {
        let context = try #require(CGContext(data: nil, width: 11600, height: 11400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let grey = try #require(context.makeImage())
        return Array(try #require(ImageViewTests.file("public.png", [grey])))
    }

    /// What is not drawn is a sentence, never a blank pane and never part of a picture: a PNG cut
    /// short (which the system would draw the top of), an image of a kind by its bytes that the
    /// system decodes nothing from (as on a Mac without that decoder), and one that says it has more
    /// pixels than are drawn. The keys the image held stay the pane's (⌘W still closes the file,
    /// never a terminal) and never rest on a hidden image, and come back to the image when the
    /// whole file does.
    @Test func anImageThatIsCutOrCannotBeDrawnIsTheSentence() async throws {
        let whole = try Self.image(300, 100)
        let (door, _, bench, _, pane) = try await Self.opened(whole)
        #expect(await RunnerTabTests.until(10) { pane.image.isDrawn && pane.factsWords != nil })
        let window = try #require(pane.window)
        window.makeFirstResponder(pane.keyView)
        try #require(window.firstResponder === pane.image && bench.filePaneHoldingKeys === pane)
        let cut = Array(whole.dropLast(6))
        try #require(NSBitmapImageRep(data: Data(cut)) != nil, "the system draws nothing of this cut PNG: the fixture proves nothing")
        door.setFile(Self.path, cut)
        #expect(await RunnerTabTests.until(10) { pane.sentenceWords == "tide.ts isn't text: a PNG image, \(OpenFile.amount(Int64(cut.count))). Sail could not draw it." }, "the pane says \(pane.sentenceWords ?? pane.factsWords ?? "nothing")")
        #expect(pane.image.isHidden && !pane.image.isDrawn && pane.factsWords == nil && window.firstResponder !== pane.image, "the keys were left on a hidden image")
        #expect(bench.filePaneHoldingKeys === pane, "the keys the image held are no longer the file pane's: ⌘W would close a terminal")
        door.setFile(Self.path, whole)
        #expect(await RunnerTabTests.until(10) { pane.image.isDrawn && pane.sentenceWords == nil && window.firstResponder === pane.image }, "the whole file again did not take the keys back")
        let unknown = Array("RIFF".utf8) + [0x10, 0, 0, 0] + Array("WEBPVP8L".utf8) + [4, 0, 0, 0, 1, 2, 3, 4]
        door.setFile(Self.path, unknown)
        #expect(await RunnerTabTests.until(10) { pane.sentenceWords == "tide.ts isn't text: a WebP image, 24 bytes. Sail could not draw it." }, "the pane says \(pane.sentenceWords ?? pane.factsWords ?? "nothing")")
        #expect(pane.image.isHidden)
        door.setFile(Self.path, try Self.pastThePixelCeiling())
        #expect(await RunnerTabTests.until(10) { pane.sentenceWords == "tide.ts is 11600 × 11400 pixels. Sail shows images up to 128 megapixels." }, "the pane says \(pane.sentenceWords ?? pane.factsWords ?? "nothing")")
        #expect(pane.image.isHidden && pane.image.source == nil)
    }

    /// An AVIF, a HEIC and a WebP open as the image, each from a real file kept in the tests.
    @Test func anAVIFAHEICAndAWebPAreDrawn() async throws {
        for (kind, name, size) in [("public.avif", "AVIF", "16 × 12"), ("public.heic", "HEIF", "16 × 12"), ("org.webmproject.webp", "WebP", "1 × 1")] {
            let bytes = Array(try #require(ImageViewTests.fixtures[kind]))
            let (_, _, _, _, pane) = try await Self.opened(bytes)
            #expect(await RunnerTabTests.until(10) { pane.factsWords == "\(name) · \(size) · \(OpenFile.amount(Int64(bytes.count)))" && pane.image.isDrawn }, "\(kind): the pane says \(pane.factsWords ?? pane.sentenceWords ?? "nothing")")
        }
    }

    /// At the least window an image wider than the pane is fitted inside it with the scale's room
    /// around it, its line inside the pane and cut with an ellipsis sooner than clipped.
    @Test func atTheLeastWindowTheImageFitsAndItsLineStaysInside() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(try Self.image(2000, 500, as: .jpeg), width: Double(ShellApp.leastFrame.width))
        #expect(await RunnerTabTests.until(10) { pane.image.isDrawn && pane.factsWords != nil })
        bench.layoutSubtreeIfNeeded()
        let shown = pane.image.shown, room = pane.image.bounds.insetBy(dx: Look.Space.l - 0.5, dy: Look.Space.l - 0.5)
        #expect(room.contains(shown) && abs(Double(shown.width) - (Double(pane.image.bounds.width) - 2 * Look.Space.l)) < 1, "shown at \(shown) in \(pane.image.bounds)")
        #expect(abs(Double(shown.midX - pane.image.bounds.midX)) <= 0.5 && abs(Double(shown.midY - pane.image.bounds.midY)) <= 0.5)
        #expect(Double(pane.facts.frame.minX) == Look.Space.m && Double(pane.facts.frame.maxX) <= Double(pane.bounds.width) - Look.Space.m && pane.facts.lineBreakMode == .byTruncatingTail)
        #expect(pane.image.frame.minY >= pane.facts.frame.maxY && pane.bounds.contains(pane.image.frame), "the image runs under its line or out of the pane")
    }

    /// A Markdown file opens in Preview, the keys in it, and Raw puts them in the text; the hidden
    /// view never keeps them. The choice is the person's for the next Markdown file, on this Mac
    /// across launches; View's Show Raw and Show Preview, ⇧⌘P, switch as the title's switch does.
    @Test func aMarkdownFileOpensInTheModeLastChosenWithTheKeysInIt() async throws {
        let (_, shell, bench, panel, pane) = try await Self.opened(Array("# Tide\n\nWords.\n".utf8), named: "README.md")
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let window = try #require(pane.window)
        #expect(pane.mode == .preview && !pane.preview.isHidden && window.firstResponder === pane.preview, "the keys are in \(String(describing: window.firstResponder))")
        pane.header.mode.step(1)
        #expect(pane.preview.isHidden && window.firstResponder === pane.editor, "in Raw the keys are in \(String(describing: window.firstResponder))")
        #expect(MarkdownMode.stored(in: bench.defaults) == .raw)
        let view = try #require(shell.menu().items.compactMap(\.submenu).first { $0.title == "View" })
        let item = try #require(view.items.first { $0.action == #selector(FilePane.toggleMarkdown(_:)) })
        #expect(item.keyEquivalent == "P" && item.keyEquivalentModifierMask == [.command, .shift] && item.target == nil)
        #expect(window.firstResponder?.tryToPerform(#selector(FilePane.toggleMarkdown(_:)), with: item) == true && pane.mode == .preview)
        #expect(window.firstResponder === pane.preview, "the keys are in \(String(describing: window.firstResponder)), not the preview")
        pane.header.mode.step(1)
        pane.onClose(false)
        #expect(panel.openFile(FileName(FilesPanelTests.root + "/README.md")))
        let again = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane })
        #expect(again !== pane && again.mode == .raw && again.header.mode.chosen == .raw, "the next Markdown file did not open in Raw")
    }

    /// ⌘+ ⌘− ⌘0 are the View menu's own three items, sent down the responder chain: the image
    /// answers them while it holds the keys and the terminal's text stays as it was; the terminal
    /// answers them while it does, and the image stays as it was.
    @Test func theViewMenusSizeKeysGoToWhoeverHoldsTheKeys() async throws {
        let (_, shell, bench, _, pane) = try await Self.opened(try Self.image(300, 100))
        #expect(await RunnerTabTests.until(10) { pane.image.isDrawn && pane.factsWords != nil })
        bench.layoutSubtreeIfNeeded()
        try #require(pane.image.zoom == 1 && pane.image.percent == nil, "a 300 × 100 image is not at its own pixels in this pane: zoom \(pane.image.zoom)")
        let view = try #require(shell.menu().items.compactMap(\.submenu).first { $0.title == "View" })
        func item(_ title: String, _ key: String) throws -> NSMenuItem {
            let item = try #require(view.items.first { $0.title == title && $0.keyEquivalent == key }, "View has no \(title) on ⌘\(key)")
            #expect(item.keyEquivalentModifierMask == .command && item.target == nil)
            return item
        }
        let bigger = try item("Bigger", "+"), smaller = try item("Smaller", "-"), actual = try item("Actual Size", "0")
        func pick(_ item: NSMenuItem, from responder: NSResponder?) -> Bool {
            item.action.flatMap { responder?.tryToPerform($0, with: item) } ?? false
        }
        let window = try #require(pane.window), terminal = try #require(Self.terminal(in: bench))
        let points = terminal.fontPoints
        window.makeFirstResponder(pane.keyView)
        #expect(pick(bigger, from: window.firstResponder) && pane.image.percent == 200 && terminal.fontPoints == points, "⌘+ on the image: \(pane.image.percent ?? 0)%, terminal \(terminal.fontPoints) pt")
        #expect(pick(smaller, from: window.firstResponder) && pane.image.percent == nil)
        #expect(pick(bigger, from: window.firstResponder) && pick(actual, from: window.firstResponder) && pane.image.percent == nil && terminal.fontPoints == points)
        window.makeFirstResponder(terminal)
        #expect(pick(bigger, from: window.firstResponder) && terminal.fontPoints > points && pane.image.percent == nil, "⌘+ on the terminal: \(terminal.fontPoints) pt, image \(pane.image.percent ?? 0)%")
        #expect(pick(actual, from: window.firstResponder) && terminal.fontPoints == points)
    }

    static func terminal(in view: NSView) -> TerminalView? {
        (view as? TerminalView) ?? view.subviews.lazy.compactMap { terminal(in: $0) }.first
    }

    /// The tab's file closed, the decoded picture is gone from memory: nothing holds its bitmap.
    @Test func aClosedImageLeavesNoBitmapBehind() async throws {
        weak var bitmap: AnyObject?
        let bench: WorkbenchView
        do {
            let (_, _, opened, _, pane) = try await Self.opened(try Self.image(300, 100))
            #expect(await RunnerTabTests.until(10) { pane.image.isDrawn && pane.factsWords != nil })
            bench = opened
            bitmap = try #require(pane.image.bitmap)
        }
        try #require(bitmap != nil)
        #expect(bench.closeFile())
        #expect(await RunnerTabTests.until(10) { bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane } == nil && bitmap == nil }, "the decoded image outlived its closed tab")
    }

    /// A workspace on this Mac opens an image as a runner's does.
    @Test func anImageOfThisMacsIsDrawn() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await LocalWorkspacesViewTests.shell(door, folders: ["sail"])
        let bench = shell.thisMac, sail = bench.locals.home + "/sail", file = sail + "/chart.png", bytes = try Self.image(300, 100)
        try Data(bytes).write(to: URL(filePath: file))
        shell.select(.sessions)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { LocalWorkspacesViewTests.titles(bench).last == "sail" })
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await RunnerTabTests.until(10) { panel.tree.folders[panel.tree.root]?.entries.contains { $0.name == "chart.png" } == true }, "the folder was not listed")
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane })
        #expect(await RunnerTabTests.until(10) { pane.factsWords == "PNG · 300 × 100 · \(OpenFile.amount(Int64(bytes.count)))" && pane.image.isDrawn }, "the pane says \(pane.factsWords ?? pane.sentenceWords ?? "nothing")")
        let wide = try Self.image(64, 48, as: .jpeg)
        try Data(wide).write(to: URL(filePath: file), options: .atomic)
        #expect(await RunnerTabTests.until(10) { pane.factsWords == "JPEG · 64 × 48 · \(OpenFile.amount(Int64(wide.count)))" }, "replaced on disk, the pane says \(pane.factsWords ?? pane.sentenceWords ?? "nothing")")
    }

    /// M14a: a file that is not text is one sentence and Copy Path.
    @Test func aFileThatIsNotTextIsASentence() async throws {
        let (_, _, _, _, pane) = try await Self.opened([0x50, 0x4B, 0x03, 0x04, 0, 1, 2, 3])
        #expect(await RunnerTabTests.until(10) { pane.sentenceWords == "tide.ts isn't text: a zip archive, 8 bytes." })
        #expect(pane.scroll.isHidden)
    }

    /// F13: opening, typing, undoing, discarding, hiding the panel and showing it again, and
    /// following changes write nothing: the door hears only listings, reads, watches and cancels.
    @Test func nothingIsWrittenWithoutASave() async throws {
        let (door, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        pane.editor.insertText("typed", replacementRange: NSRange(location: 0, length: 0))
        pane.editor.undoManager?.undo()
        pane.editor.insertText("again", replacementRange: NSRange(location: 0, length: 0))
        door.setFile(Self.path, Array("theirs\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.noteWords == "Changed on the workspace while you typed." })
        pane.discardPressed()
        bench.toggleFiles(nil)
        bench.toggleFiles(nil)
        #expect(await RunnerTabTests.until(10) { pane.editor.string == "theirs\n" })
        let written = door.filesReceived.filter { frame in
            switch frame {
            case .filesList, .filesRead, .filesWatch, .filesCancel, .filesStat: false
            default: true
            }
        }
        #expect(written.isEmpty, "frames other than reads reached the door: \(written)")
    }

    /// ⌘W with the keys in the file pane closes the file, never a terminal.
    @Test func commandWInTheFileClosesTheFileNotATerminal() async throws {
        let (_, _, bench, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let terminals = bench.model.panes.count
        bench.window?.makeFirstResponder(pane.editor)
        bench.closePane(nil)
        #expect(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane } == nil && panel.filePane == nil, "the file did not close")
        #expect(bench.model.panes.count == terminals, "a terminal closed")
    }

    /// With nothing in the window holding the keys, ⌘W closes the file if the keys were last in it,
    /// never a terminal; once a terminal took the keys, the file no longer counts as holding them.
    @Test func withNothingHoldingTheKeysCommandWClosesTheFileTheyWereLastIn() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let window = try #require(bench.window), terminal = try #require(bench.focused)
        window.makeFirstResponder(terminal.terminal)
        window.makeFirstResponder(pane.editor)
        window.makeFirstResponder(nil)
        #expect(await RunnerTabTests.until(2) { bench.filePaneHoldingKeys === pane }, "the file the keys were last in does not count as holding them")
        window.makeFirstResponder(terminal.terminal)
        window.makeFirstResponder(nil)
        #expect(await RunnerTabTests.until(2) { bench.filePaneHoldingKeys == nil }, "the file still counts after a terminal took the keys")
        window.makeFirstResponder(pane.editor)
        window.makeFirstResponder(nil)
        let terminals = bench.model.panes.count
        #expect(await RunnerTabTests.until(2) { bench.filePaneHoldingKeys === pane })
        bench.closePane(nil)
        #expect(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane } == nil && bench.model.panes.count == terminals, "⌘W with the keys last in the file closed a terminal or left the file")
    }

    /// Hiding the files panel leaves the file open, connected; a zoomed terminal hides the pane
    /// until the zoom ends.
    @Test func hidingTheTreeKeepsTheFileAndAZoomHidesIt() async throws {
        let (door, _, bench, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        bench.toggleFiles(nil)
        bench.layoutSubtreeIfNeeded()
        #expect(panel.isHidden && !pane.isHidden && pane.superview != nil, "hiding the tree closed the file")
        #expect(await RunnerTabTests.until(10) { door.filesConnections == 1 }, "the file's connection ended with the tree")
        bench.splitRight(nil)
        #expect(bench.model.selectedTab?.layout.leaves.count == 2, "the terminal did not split")
        bench.zoomSplit(nil)
        bench.layoutSubtreeIfNeeded()
        #expect(bench.model.selectedTab?.zoomed != nil && pane.isHidden, "a zoomed terminal left the pane shown")
        bench.zoomSplit(nil)
        bench.layoutSubtreeIfNeeded()
        #expect(!pane.isHidden)
    }

    /// The keys move from the terminal to the file pane and on to the tree by Select Next Split,
    /// and back by Select Previous Split, as between panes.
    @Test func theKeysMoveToTheFileAsBetweenPanes() async throws {
        let (_, _, bench, panel, pane) = try await Self.opened(Array("one\n".utf8))
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        let terminal = try #require(bench.focused)
        bench.window?.makeFirstResponder(terminal.terminal)
        bench.selectNextSplit(nil)
        #expect(bench.window?.firstResponder === pane.editor, "the keys did not move to the file")
        bench.selectNextSplit(nil)
        #expect((bench.window?.firstResponder as? NSView)?.isDescendant(of: panel) == true, "the keys did not move on to the tree")
        bench.selectPreviousSplit(nil)
        #expect(bench.window?.firstResponder === pane.editor, "the keys did not move back to the file")
        bench.selectPreviousSplit(nil)
        #expect(bench.window?.firstResponder === terminal.terminal, "the keys did not move back to the terminal")
    }

    /// At the least frame the pane takes the terminals' place, and moving the keys to the terminal
    /// puts it behind, its text kept.
    @Test func atTheLeastFrameThePaneTakesTheTerminalsPlaceAndGivesItBack() async throws {
        let (_, _, bench, _, pane) = try await Self.opened(Array("one\n".utf8), width: 700)
        #expect(await RunnerTabTests.until(10) { pane.editor.isEditable })
        bench.layoutSubtreeIfNeeded()
        #expect(!pane.isHidden, "the pane did not come forward")
        let terminal = try #require(bench.focused)
        bench.window?.makeFirstResponder(pane.editor)
        bench.selectPreviousSplit(nil)
        bench.layoutSubtreeIfNeeded()
        #expect(pane.isHidden && bench.window?.firstResponder === terminal.terminal && pane.editor.string == "one\n", "the terminal was not given back its place")
        let view = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id] })
        view.stage.focusPane()
        bench.layoutSubtreeIfNeeded()
        #expect(!pane.isHidden && pane.covering, "Show Terminal is not offered where the pane covers the terminals")
        pane.onShowBehind()
        bench.layoutSubtreeIfNeeded()
        #expect(pane.isHidden && bench.window?.firstResponder === terminal.terminal, "Show Terminal did not bring the terminal forward")
    }
}

/// Holds each wait until let through, one at a time, in order: a test's hand on a timer.
@MainActor final class Turnstile {
    private var held: [CheckedContinuation<Void, Never>] = []
    private var through = 0
    private var watching: [(count: Int, go: CheckedContinuation<Void, Never>)] = []

    var waiting: Int {
        held.count
    }

    func wait() async {
        await withCheckedContinuation { held.append($0) }
        through += 1
        let ready = watching.filter { $0.count <= through }
        watching.removeAll { $0.count <= through }
        ready.forEach { $0.go.resume() }
    }

    func letOne() {
        guard !held.isEmpty else { return }
        held.removeFirst().resume()
    }

    /// Returns once `count` waits have returned.
    func passed(_ count: Int) async {
        guard through < count else { return }
        await withCheckedContinuation { watching.append((count, $0)) }
    }
}

/// Counts what TextKit lays out in a text view: the layout fragments its layout manager makes and
/// the viewport layouts its controller runs, standing in as both delegates and handing on to the
/// view everything the view's own delegate does. TextKit calls it on the main thread alone.
final class TextKitCounter: NSObject, NSTextLayoutManagerDelegate, NSTextViewportLayoutControllerDelegate, @unchecked Sendable {
    private(set) var fragments = 0
    private(set) var viewportLayouts = 0
    private weak var view: (any NSTextViewportLayoutControllerDelegate)?

    @MainActor init(_ editor: NSTextView) {
        super.init()
        guard let manager = editor.textLayoutManager else { return }
        view = manager.textViewportLayoutController.delegate
        manager.delegate = self
        manager.textViewportLayoutController.delegate = self
    }

    func textLayoutManager(_: NSTextLayoutManager, textLayoutFragmentFor _: any NSTextLocation, in element: NSTextElement) -> NSTextLayoutFragment {
        fragments += 1
        return NSTextLayoutFragment(textElement: element, range: element.elementRange)
    }

    func viewportBounds(for controller: NSTextViewportLayoutController) -> CGRect {
        view?.viewportBounds(for: controller) ?? .zero
    }

    func textViewportLayoutController(_ controller: NSTextViewportLayoutController, configureRenderingSurfaceFor fragment: NSTextLayoutFragment) {
        view?.textViewportLayoutController(controller, configureRenderingSurfaceFor: fragment)
    }

    func textViewportLayoutControllerWillLayout(_ controller: NSTextViewportLayoutController) {
        view?.textViewportLayoutControllerWillLayout?(controller)
    }

    func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        viewportLayouts += 1
        view?.textViewportLayoutControllerDidLayout?(controller)
    }
}
