import AppKit
import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailControls
import SailLook
@testable import SailShell
import SailVT
import SailWorkbench
import Testing

/// A change of look recolours and lays nothing out, and colours each symbol once per look (the
/// spec `sail-app-a-change-of-look-holds-the-main-thread-briefly`, I2 and I3).
@MainActor @Suite struct LookSwitchTests {
    init() {
        ExitWatch.install()
    }

    /// What changes of look between looks already shown cost a window that owes them nothing, the
    /// looks set by `apply`: each a layout pass of a view of ours (``LayoutPasses``), a stack view
    /// declaring its constraints again, a text's storage edited, a view made again
    /// (``RecolourWatch``, the drive's own count) or one moved.
    /// Empty when the changes only recoloured. AppKit's own views newly owing a layout or their
    /// constraints are printed, not judged: a button given its image for the look owes them.
    static func laidOut(by apply: (Look) -> Void, in window: NSWindow, from look: Look) throws -> [String] {
        let frame = try #require(window.contentView?.superview), other: Look = look == .dark ? .light : .dark
        func settle() {
            frame.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        for shown in [look, other, look] {
            apply(shown)
            settle()
        }
        var found: [String] = []
        for next in [other, look, other, look] {
            let to = next.palette.isDark ? "dark" : "light"
            let views = RecolourWatch.views(under: frame), passes = LayoutPasses.ran, watch = RecolourWatch(over: [frame])
            defer { watch.stop() }
            let owing = Set(views.filter { $0.needsUpdateConstraints || $0.needsLayout }.map { ObjectIdentifier($0) })
            apply(next)
            let newly = views.filter { ($0.needsUpdateConstraints || $0.needsLayout) && !owing.contains(ObjectIdentifier($0)) }
            let stacks = newly.filter { $0 is NSStackView }
            if !stacks.isEmpty { found.append("to \(to), stack views declare their constraints again: \(RecolourWatch.named(stacks))") }
            print("a change of look to \(to) flags for constraints or layout: \(newly.isEmpty ? "nothing" : RecolourWatch.named(newly))")
            settle()
            if let laid = LayoutPasses.said(since: passes) { found.append("to \(to), laid out: \(laid)") }
            if watch.edits > 0 { found.append("to \(to), \(watch.edits) edits of a text's storage") }
            if !watch.made.isEmpty || RecolourWatch.views(under: frame).count != views.count { found.append("to \(to), views made again or gone: \(RecolourWatch.named(watch.made))") }
            if !watch.moved.isEmpty { found.append("to \(to), moved: \(RecolourWatch.named(watch.moved))") }
        }
        return found
    }

    static func window(_ content: NSView, _ size: NSSize) -> NSWindow {
        let window = KeyWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        content.frame = NSRect(origin: .zero, size: size)
        window.contentView = content
        window.orderFront(nil)
        return window
    }

    /// I1: with four panes in the workbench and its files open, a change of look between looks
    /// shown lays out no view of the window, the tabs' panes among them.
    @Test func aChangeOfLookLaysNothingOut() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        shell.select(.sessions)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac
        let place = Place.thisMac(folder: "/")
        for name in ["a", "b", "c", "d"] {
            let id = bench.model.newTab(session: "mac-look-\(name)", place: place)
            let pane = try #require(bench.model.panes[id])
            try #require(bench.makeView(pane, start: .attach, points: 15) != nil)
        }
        let laidOut = bench.tabLayouts
        let found = try Self.laidOut(by: shell.apply, in: shell.window, from: .light)
        #expect(found.isEmpty, "\(found.joined(separator: "; "))")
        let frame = try #require(shell.window.contentView?.superview)
        func cards() -> [Card] { RecolourWatch.views(under: frame).compactMap { $0 as? Card } }
        let saying = bench.panes.values.filter { $0.status.says != nil }.count
        #expect(bench.bannerSays == nil && cards().count == saying, "\(cards().count) cards are in the window and \(saying) say something")
        bench.tell("No folder is there.")
        let told = try #require(cards().first { $0.shown == "No folder is there." }, "the workbench's card is not in the window while it shows")
        let order = bench.subviews.firstIndex(of: told), under = bench.subviews.firstIndex(of: bench.toasts)
        #expect(cards().count == saying + 1 && order.flatMap { card in under.map { card > $0 } } == true, "the card shown does not stand over the toasts")
        #expect(bench.tabLayouts == laidOut, "changes of look laid the workbench's tabs out \(bench.tabLayouts - laidOut) times")
    }

    /// A banner with a line, a command and an action, 420 pt wide.
    static func banner(_ look: Look) throws -> Banner {
        let banner = Banner(
            .error, title: "Sail could not start dock.", line: "Run sail up dock in a terminal.", command: "sail up dock",
            action: SailButton("Try Again", kind: .secondary, size: .small, look: look, target: nil, action: nil), mono: try LabelFont(directory: LookTests.fonts), look: look
        )
        banner.frame = NSRect(x: 20, y: 20, width: 420, height: 80)
        return banner
    }

    /// A card shown with a command and both its actions, 420 pt wide.
    static func card(_ look: Look) throws -> Card {
        let card = Card(look: look, mono: try LabelFont(directory: LookTests.fonts))
        card.translatesAutoresizingMaskIntoConstraints = true
        card.show("The session ended. Run sail attach dock to return.", command: "sail attach dock", tone: .warning, button: "Start Again", second: "Close")
        card.frame = NSRect(x: 20, y: 120, width: 420, height: 110)
        return card
    }

    /// I1 and I2, scenario 1: a banner and a card with a command and its copy icon, words on their
    /// own, the kit's buttons, a toast with its progress and a shadow only change colour:
    /// no layout pass, no text set again, the words' frame and the icon's place as they were.
    @Test func theKitOnlyRecolours() throws {
        let banner = try Self.banner(.light), card = try Self.card(.light)
        let said = SaidText(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        said.show(NSAttributedString(string: "Run sail ls to list them.", attributes: [.font: NSFont.interface(.label), .foregroundColor: NSColor(Look.light.text)]), command: "sail ls")
        said.frame = NSRect(x: 20, y: 250, width: 420, height: 24)
        let buttons = [SailButton("Open", kind: .primary, look: .light, target: nil, action: nil), SailButton(icon: .copy, label: "Copy", kind: .quiet, size: .row, look: .light, target: nil, action: nil)]
        let toast = Toast(Toast.Says(.working(0.25), words: "Copying 3 of 12 to docs", detail: "41 MB of 120 MB", action: "Stop"), look: .light)
        toast.frame = NSRect(x: 20, y: 290, width: ToastMeasure.width, height: toast.height(at: ToastMeasure.width))
        let shadow = ShadowView(.floating, look: .light)
        shadow.frame = NSRect(x: 20, y: 340, width: 420, height: 60)
        let content = NSView()
        let window = Self.window(content, NSSize(width: 520, height: 520))
        defer { window.orderOut(nil) }
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(origin: NSPoint(x: 20 + 120 * Double(index), y: 420), size: button.intrinsicContentSize)
        }
        ([banner, card, said, toast, shadow] + buttons).forEach { content.addSubview($0) }
        content.layoutSubtreeIfNeeded()
        let found = try Self.laidOut(by: { look in
            banner.look = look
            banner.action?.look = look
            card.look = look
            said.look = look
            buttons.forEach { $0.look = look }
            toast.look = look
            shadow.look = look
        }, in: window, from: .light)
        #expect(found.isEmpty, "\(found.joined(separator: "; "))")
        toast.look = .dark
        shadow.look = .dark
        #expect(toast.progress?.bar.backgroundColor == NSColor(SpinnerInk.working(.dark).arc).cgColor, "the toast's progress kept the other look's ink")
        #expect(shadow.cast.first?.shadowColor == NSColor(Tint(Look.Shadow.floating.layers(.dark)[0].color.rgb)).cgColor, "the shadow kept the other look's colour")
    }

    /// I2: a banner's and a card's words and the command's wash, recoloured where they stand, are
    /// drawn to the pixel as ones made in that look, in both looks and back again.
    @Test func wordsRecolouredAreDrawnAsWordsMadeInTheLook() throws {
        let content = NSView()
        let window = Self.window(content, NSSize(width: 520, height: 520))
        defer { window.orderOut(nil) }
        let banner = try Self.banner(.light), card = try Self.card(.light)
        [banner, card].forEach { content.addSubview($0) }
        for look in [Look.dark, .light, .dark] {
            banner.look = look
            card.look = look
            let made: [NSView] = [try Self.banner(look), try Self.card(look)]
            made.forEach { content.addSubview($0) }
            content.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            for (recoloured, made) in zip([banner.said, card.said], [(made[0] as? Banner)?.said, (made[1] as? Card)?.said]) {
                let made = try #require(made), washes = InlineCode.washes(in: recoloured.text)
                try #require(!recoloured.text.bounds.isEmpty && !made.text.bounds.isEmpty, "words not laid out: \(recoloured.superview?.frame ?? .zero) \(recoloured.frame) \(recoloured.text.frame), made \(made.superview?.frame ?? .zero) \(made.frame) \(made.text.frame)")
                #expect(washes.count == 1 && washes.allSatisfy { $0.wash == NSColor(look.fillHover) }, "the command's wash is \(washes.map { $0.wash })")
                #expect(recoloured.copyControl.look == look && recoloured.frame == made.frame && recoloured.copyControl.frame == made.copyControl.frame)
                let drawn = try ChatPaneTests.drawn(recoloured.text, scale: 2).tiffRepresentation, fresh = try ChatPaneTests.drawn(made.text, scale: 2).tiffRepresentation
                #expect(drawn != nil && drawn == fresh, "words recoloured to \(look.palette.isDark ? "dark" : "light") are not drawn as words made in it")
                recoloured.text.setSelectedRange(NSRange(location: 0, length: recoloured.text.string.count))
                let selected = try ChatPaneTests.drawn(recoloured.text, scale: 2).tiffRepresentation
                recoloured.text.setSelectedRange(NSRange(location: 0, length: 0))
                let deselected = try ChatPaneTests.drawn(recoloured.text, scale: 2).tiffRepresentation
                #expect(selected != fresh, "words selected are drawn as words that are not: the comparison sees no selection")
                #expect(deselected == fresh, "words selected and let go in \(look.palette.isDark ? "dark" : "light") are not drawn as words made in it")
            }
            made.forEach { $0.removeFromSuperview() }
        }
        let dark = try ChatPaneTests.drawn(banner.said.text, scale: 2).tiffRepresentation
        banner.look = .light
        #expect(try ChatPaneTests.drawn(banner.said.text, scale: 2).tiffRepresentation != dark, "the words in light are drawn as in dark: the comparison sees no colour")
    }

    /// I3: the rail's and the strip's symbols are non-template images coloured for the look, no
    /// button carries a tint for Core Animation to apply, and a look returned to hands back the
    /// very images it had.
    @Test func symbolsAreColouredOncePerLook() throws {
        let shell = try WorkbenchLookTests.shell(.dark)
        let strip = shell.thisMac.strip
        strip.showsTabs = true
        strip.show(WorkbenchLookTests.items(), selected: TabID(1))
        let rail = Rail.Item.allCases.compactMap { shell.rail.button($0) }
        let strips: [NSButton] = [strip.add as NSButton] + strip.tabs.map { $0.close as NSButton }
        let marks = strip.tabs.map(\.zoomMark)
        func images() -> [NSImage?] {
            rail.map(\.image) + strips.map(\.image) + marks.map(\.image)
        }
        shell.apply(.dark)
        let dark = images()
        shell.apply(.light)
        let light = images()
        shell.apply(.dark)
        let again = images()
        #expect(zip(dark, again).allSatisfy { $0 === $1 }, "a look returned to made its symbols again")
        #expect(zip(dark, light).allSatisfy { $0 !== $1 }, "a symbol kept its image across a change of look")
        for button in rail + strips {
            #expect(button.contentTintColor == nil, "\(button.tip ?? "a button") is tinted at each change of look")
            #expect(button.image?.isTemplate == false, "\(button.tip ?? "a button")'s symbol is a template")
        }
        #expect(marks.allSatisfy { $0.contentTintColor == nil && $0.image?.isTemplate == false })
    }

    /// M3: a pane hidden at a change of look does no work for it, however many changes come; shown
    /// again, it paints once, in the look now.
    @Test func aHiddenPanePaintsNothingAtASwitchAndOnceWhenShownInTheLookNow() throws {
        let shell = try WorkbenchLookTests.shell(.light)
        shell.select(.sessions)
        #expect(shell.account.isHidden && shell.workspaces.isHidden && shell.welcome.isHidden)
        let account = shell.account.lookPaints, workspaces = shell.workspaces.lookPaints, welcome = shell.welcome.lookPaints
        for look in [Look.dark, .light, .dark, .light, .dark] {
            shell.apply(look)
        }
        #expect(shell.account.lookPaints == account, "the hidden Account pane painted \(shell.account.lookPaints - account) times")
        #expect(shell.workspaces.lookPaints == workspaces, "the hidden Workspaces pane painted \(shell.workspaces.lookPaints - workspaces) times")
        #expect(shell.welcome.lookPaints == welcome, "the hidden welcome painted \(shell.welcome.lookPaints - welcome) times")
        let canvas = NSColor(Look.dark.canvas).cgColor
        shell.select(.workspaces)
        #expect(shell.welcome.lookPaints == welcome + 1 && shell.welcome.layer?.backgroundColor == canvas, "shown, the welcome paints once, in the look now")
        shell.flow.show(AccountPaneTests.someone)
        shell.select(.account)
        #expect(shell.account.lookPaints == account + 1 && shell.account.layer?.backgroundColor == canvas, "shown, it paints once, in the look now")
        shell.select(.workspaces)
        #expect(shell.workspaces.lookPaints == workspaces + 1 && shell.workspaces.layer?.backgroundColor == canvas, "shown, it paints once, in the look now")
    }

    /// I3: once both looks were shown, a change of look resolves no symbol: every image it hands a
    /// button was made before (``SymbolInk/resolutions``).
    @Test func aChangeOfLookBetweenLooksShownResolvesNoSymbol() throws {
        let shell = try WorkbenchLookTests.shell(.dark)
        let strip = shell.thisMac.strip
        strip.showsTabs = true
        strip.show(WorkbenchLookTests.items(), selected: TabID(1))
        shell.apply(.light)
        shell.apply(.dark)
        let resolved = SymbolInk.resolutions
        for look in [Look.light, .dark, .light, .dark] {
            shell.apply(look)
        }
        #expect(SymbolInk.resolutions == resolved, "four changes of look resolved \(SymbolInk.resolutions - resolved) symbols")
    }

    /// A card given where it stands is in its host only while it shows, among the host's views
    /// where it was told and held as it was told; hidden, a change of look costs it nothing, and
    /// shown again it is drawn, to the pixel and in every frame, as a card made in the look now. The
    /// keys a click in its words took go back to their holder as it goes.
    @Test func aCardStandsInItsHostOnlyWhileItShows() throws {
        let host = NSView(), under = KeyTaker(frame: NSRect(x: 0, y: 0, width: 520, height: 520)), over = NSView()
        let window = Self.window(host, NSSize(width: 520, height: 520))
        defer { window.orderOut(nil) }
        [under, over].forEach { host.addSubview($0) }
        let mono = try LabelFont(directory: LookTests.fonts)
        func stood(_ look: Look) -> Card {
            let card = Card(look: look, mono: mono)
            card.stand(in: host, .above, under, held: [card.centerXAnchor.constraint(equalTo: host.centerXAnchor), card.topAnchor.constraint(equalTo: host.topAnchor, constant: 40)])
            return card
        }
        func show(_ card: Card) {
            card.show("The session ended. Run sail attach dock to return.", command: "sail attach dock", tone: .warning, button: "Start Again", second: "Close")
            host.layoutSubtreeIfNeeded()
        }
        let card = stood(.light)
        #expect(card.superview == nil && card.shown == nil && host.subviews == [under, over], "a card that says nothing is in its host")
        show(card)
        let shown = card.frame
        #expect(card.superview === host && host.subviews == [under, card, over] && card.offers == ["Start Again", "Close"] && card.returns)
        #expect(abs(shown.midX - host.bounds.midX) < 1 && shown.maxY == host.bounds.maxY - 40 && shown.width > 100 && shown.height > 40, "the card shown stands at \(shown)")
        #expect(window.makeFirstResponder(under))
        card.said.text.takeKeys()
        #expect(window.firstResponder === card.said.text, "a click in the card's words did not take the keys")
        card.hide()
        #expect(card.superview == nil && card.shown == nil && card.offers.isEmpty && !card.returns && host.subviews == [under, over], "a card hidden is still in its host")
        #expect(window.firstResponder === under, "the keys did not go back to their holder as the card went: \(String(describing: window.firstResponder))")
        let measured = WordSizes.measured, passes = LayoutPasses.ran
        for look in [Look.dark, .light, .dark] {
            card.look = look
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        #expect(card.said.look == .light && WordSizes.measured == measured && LayoutPasses.said(since: passes) == nil, "a hidden card worked at a change of look")
        show(card)
        let made = stood(.dark)
        show(made)
        #expect(host.subviews == [under, made, card, over] && card.frame == shown && made.frame == shown, "shown again the card stands at \(card.frame), one made in the look at \(made.frame), first at \(shown)")
        #expect(card.said.look == .dark && card.layer?.backgroundColor == made.layer?.backgroundColor && card.layer?.borderColor == made.layer?.borderColor)
        let frames = RecolourWatch.views(under: card).map(\.frame), fresh = RecolourWatch.views(under: made).map(\.frame)
        #expect(frames == fresh, "a card shown after a change of look while hidden is laid out as \(frames), one made in the look as \(fresh)")
        for (again, new) in zip(RecolourWatch.views(under: card), RecolourWatch.views(under: made)) where again is SelectableText || again is SailButton {
            let drawn = try ChatPaneTests.drawn(again, scale: 2).tiffRepresentation, fresh = try ChatPaneTests.drawn(new, scale: 2).tiffRepresentation
            #expect(!again.bounds.isEmpty && drawn != nil && drawn == fresh, "\(type(of: again)) of a card shown after a change of look while hidden is not drawn as one made in the look")
        }
    }

    /// A button given a new look measures no words, in its layout pass or as it draws, and is drawn
    /// to the pixel as a button made in that look, its label whole or cut; new words are measured.
    @Test func aButtonRecolouredMeasuresNothingAndIsDrawnAsOneMadeInTheLook() throws {
        let content = NSView(), mono = try LabelFont(directory: LookTests.fonts)
        let window = Self.window(content, NSSize(width: 520, height: 200))
        defer { window.orderOut(nil) }
        func buttons(_ look: Look) -> [SailButton] {
            let made = [
                SailButton("Open Again", kind: .primary, look: look, target: nil, action: nil), SailButton("Reconnect Now", kind: .secondary, size: .small, icon: .copy, look: look, target: nil, action: nil),
                SailButton("a-workspace-with-a-long-name", kind: .quiet, popUp: true, look: look, target: nil, action: nil), SailButton(icon: .copy, label: "Copy", kind: .quiet, size: .row, look: look, target: nil, action: nil),
            ]
            made[0].shortcut("\r", mono: mono)
            made[2].widest = 120
            for (index, button) in made.enumerated() {
                button.frame = NSRect(origin: NSPoint(x: 10 + 125 * Double(index), y: 20), size: button.intrinsicContentSize)
                content.addSubview(button)
            }
            return made
        }
        let recoloured = buttons(.light)
        #expect(recoloured[2].isCut && recoloured.allSatisfy { $0.cell?.title == "" }, "AppKit holds a title to measure: \(recoloured.map { $0.cell?.title ?? "none" })")
        for look in [Look.dark, .light] {
            recoloured.forEach { $0.look = look }
            content.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        for look in [Look.dark, .light, .dark] {
            let measured = WordSizes.measured
            recoloured.forEach {
                $0.look = look
                $0.needsLayout = true
            }
            content.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            #expect(WordSizes.measured == measured, "given a new look, laid out and drawn, the buttons measured words \(WordSizes.measured - measured) times")
            let made = buttons(look)
            for (recoloured, made) in zip(recoloured, made) {
                #expect(recoloured.frame.size == made.frame.size && recoloured.arrangement().label == made.arrangement().label)
                let drawn = try ChatPaneTests.drawn(recoloured, scale: 2).tiffRepresentation, fresh = try ChatPaneTests.drawn(made, scale: 2).tiffRepresentation
                #expect(drawn != nil && drawn == fresh, "\(recoloured.title) recoloured is not drawn as one made in the look")
            }
            made.forEach { $0.removeFromSuperview() }
        }
        let dark = try ChatPaneTests.drawn(recoloured[0], scale: 2).tiffRepresentation
        recoloured[0].look = .light
        let light = try ChatPaneTests.drawn(recoloured[0], scale: 2).tiffRepresentation
        #expect(dark != light, "the comparison sees no colour")
        let fresh = WordSizes.measured
        recoloured.forEach { button in (0 ..< 3).forEach { _ in _ = try? ChatPaneTests.drawn(button, scale: 2) } }
        #expect(WordSizes.measured == fresh, "a button drawn again measured its words \(WordSizes.measured - fresh) times")
        recoloured[0].title = "Open"
        _ = recoloured[0].intrinsicContentSize
        #expect(WordSizes.measured == fresh + 1 && recoloured[0].title == "Open", "new words were measured \(WordSizes.measured - fresh) times")
    }

    /// The side panel's rows are given a new look where they stand: no row, cell or content made
    /// again, none filled afresh, each drawn in the look now.
    @Test func theSidePanelsRowsAreRecolouredWhereTheyStand() throws {
        var model = WorkspacesModel(person: WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "127.0.0.1", builds: true), on: .mac)
        let projects = ["demo", "harbor", "quarry"].map { ProjectSummary(name: $0, containerStatus: .known(.running), template: .known(.ready)) }
        _ = model.projectsListed(.success(ProjectList(projects: projects, total: projects.count)))
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = Self.window(panel, NSSize(width: 300, height: 600))
        defer { window.orderOut(nil) }
        panel.render(model.panel)
        panel.layoutSubtreeIfNeeded()
        func cells() -> [SidebarRowCell] { RecolourWatch.views(under: panel).compactMap { $0 as? SidebarRowCell } }
        let rows = cells(), fills = panel.list.fills, made = panel.list.rowsMade
        try #require(rows.count >= 3, "the panel shows \(rows.count) rows")
        let found = try Self.laidOut(by: { panel.look = $0 }, in: window, from: .light)
        #expect(found.isEmpty, "\(found.joined(separator: "; "))")
        #expect(panel.list.fills == fills && panel.list.rowsMade == made, "changes of look filled the list \(panel.list.fills - fills) times and made \(panel.list.rowsMade - made) rows")
        panel.look = .dark
        #expect(cells().count == rows.count && zip(cells(), rows).allSatisfy { $0 === $1 })
        for cell in cells() {
            let ink = cell.label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            #expect(cell.look == .dark && (ink == NSColor(Look.dark.text) || ink == NSColor(Look.dark.textTertiary)), "\(cell.label.stringValue) is drawn in \(String(describing: ink))")
        }
        let heads = RecolourWatch.views(under: panel).compactMap { $0 as? HeadCell }
        #expect(!heads.isEmpty && heads.allSatisfy { $0.look == .dark }, "a head kept the other look")
        #expect(panel.list.look == .dark)
    }

    /// The line a listing that failed leaves, given a new look where it stands, is drawn to the
    /// pixel as one made in that look.
    @Test func theLineOfAListingThatFailedIsDrawnInTheLookNow() throws {
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac)
        _ = model.projectsListed(.failure(.unreachable("lost")))
        let mono = try LabelFont(directory: LookTests.fonts), failed = model.panel
        func shown(_ look: Look) -> LeftPanel {
            let panel = LeftPanel(look: look, mono: mono)
            panel.frame = NSRect(x: 0, y: 0, width: 300, height: 600)
            panel.render(failed)
            return panel
        }
        func drawn(_ panel: LeftPanel) throws -> Data? { try ChatPaneTests.drawn(panel.emptyLine, scale: 2).tiffRepresentation }
        let panel = shown(.light), made = shown(.dark)
        try #require(!panel.emptyLine.isHidden && panel.emptyLine.stringValue == "Can’t reach the control plane.", "the panel says \(panel.emptyLine.stringValue)")
        let light = try drawn(panel)
        panel.look = .dark
        let dark = try drawn(panel), fresh = try drawn(made)
        #expect(dark != nil && dark == fresh, "the line recoloured to dark is not drawn as one made in it")
        #expect(dark != light, "the line in dark is drawn as in light: the comparison sees no colour")
        #expect(panel.emptyLine.frame == made.emptyLine.frame)
    }

    /// A list's row recoloured where it stands is drawn as the item made in the new look says, not
    /// as the one it was made for.
    @Test func aRowRecolouredTakesTheNewItem() throws {
        let list = SailList(rowStyle: .list, look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let item = { (paint: RowPaint?) in SailList.Entry.item(SailList.Item(id: "pier", name: "pier", voice: "pier", content: NSTextField(labelWithString: "pier"), paint: paint)) }
        list.entries = [item(nil)]
        list.frame = NSRect(x: 0, y: 0, width: 440, height: 160)
        list.layoutSubtreeIfNeeded()
        let row = try #require(list.rowView(atRow: 0, makeIfNecessary: true) as? SailRowView), chosen = RowPaint(RowState(chosen: true))
        try #require(row.paint != chosen)
        list.recolour([item(chosen)], look: .dark)
        #expect(list.rowView(atRow: 0, makeIfNecessary: false) === row && row.look == .dark && row.paint == chosen, "the row recoloured is drawn as \(row.paint)")
    }

    /// The watch the drive judges a switch by counts each view by itself: one laid out more than
    /// its share is said though another of its kind was laid out less, a view of any kind that
    /// moved is said, and nothing after it stopped.
    @Test func theWatchOfASwitchCountsEachViewByItself() throws {
        let content = NSView(), label = NSTextField(labelWithString: "Moved")
        let buttons = (0 ..< 2).map { _ in SailButton("Open", kind: .quiet, size: .small, look: .light, target: nil, action: nil) }
        (buttons + [label]).forEach { $0.frame = NSRect(x: 10, y: 10, width: 80, height: 24) }
        (buttons + [label]).forEach(content.addSubview)
        let window = Self.window(content, NSSize(width: 300, height: 200))
        defer { window.orderOut(nil) }
        content.layoutSubtreeIfNeeded()
        let watch = RecolourWatch(over: [content])
        for _ in 0 ..< 2 {
            buttons[0].needsLayout = true
            content.layoutSubtreeIfNeeded()
        }
        label.frame.origin.x += 1
        #expect(watch.laidOut(over: 1) == [buttons[0]] && watch.laidOut(over: 2).isEmpty, "laid out more than once: \(RecolourWatch.named(watch.laidOut(over: 1)))")
        #expect(watch.moved == [label], "moved: \(RecolourWatch.named(watch.moved))")
        watch.stop()
        buttons[0].needsLayout = true
        content.layoutSubtreeIfNeeded()
        #expect(watch.laidOut(over: 1) == [buttons[0]] && watch.laidOut(over: 2).isEmpty)
    }

    /// A line of words measures each piece once, however often it is laid out, until its words
    /// change.
    @Test func aLineOfWordsMeasuresItsPiecesOnce() throws {
        let line = WordLine(inset: 8), words = NSTextField(labelWithString: "No account yet?"), link = NSButton(title: "Enroll", target: nil, action: nil)
        line.pieces = [WordLine.Piece(words), WordLine.Piece(link, gap: 4)]
        line.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
        let window = Self.window(NSView(), NSSize(width: 420, height: 100))
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(line)
        line.layoutSubtreeIfNeeded()
        let measured = WordLine.measured, placed = [words.frame, link.frame], size = line.intrinsicContentSize
        for _ in 0 ..< 3 {
            line.needsLayout = true
            line.layoutSubtreeIfNeeded()
            _ = line.intrinsicContentSize
        }
        #expect(WordLine.measured == measured && [words.frame, link.frame] == placed, "laid out again, the line measured its pieces \(WordLine.measured - measured) times")
        words.stringValue = "No account?"
        line.wordsChanged()
        line.layoutSubtreeIfNeeded()
        #expect(WordLine.measured == measured + 2 && line.intrinsicContentSize.width < size.width && link.frame != placed[1], "new words were not measured: \(WordLine.measured - measured)")
    }
}

/// A view that takes the keys, as a terminal under a card does.
private final class KeyTaker: NSView {
    override var acceptsFirstResponder: Bool {
        true
    }
}
