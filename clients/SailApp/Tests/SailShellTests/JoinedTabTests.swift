import AppKit
import SailControls
import SailKitTestSupport
import SailLook
import SailVT
@testable import SailShell
import SailWorkbench
import Testing

/// The selected tab is a shape in the card's colour joined to the card, on the look's grey chrome
/// (the Tab Look page, option 1 on C): measured in pixels at 1x and 2x, both looks, both directions,
/// in the shell's own window, a tab chosen by a click on it and the pointer put over its neighbour.
@MainActor @Suite struct JoinedTabTests {
    init() {
        ExitWatch.install()
    }

    /// The shell's window drawn at `scale` pixels a point, read from its top. The window's own view
    /// draws flipped under its frame view, so its layer is drawn turned over when it says so.
    @MainActor struct Drawn {
        let context: CGContext
        let pixels: UnsafeMutablePointer<UInt8>
        let scale: Double
        let width: Int

        init(_ view: NSView, scale: Double) throws {
            view.layoutSubtreeIfNeeded()
            view.display()
            let width = Int(Double(view.bounds.width) * scale), height = Int(Double(view.bounds.height) * scale)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let layer = try #require(view.layer)
            if layer.contentsAreFlipped() {
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
            }
            context.scaleBy(x: scale, y: scale)
            layer.render(in: context)
            pixels = try #require(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
            self.scale = scale
            self.width = width
        }

        /// The pixel holding the point `x`, `y` points from the top.
        func at(_ x: Double, _ y: Double) -> RGB {
            let index = (Int(y * scale) * width + Int(x * scale)) * 4
            return RGB(red: pixels[index], green: pixels[index + 1], blue: pixels[index + 2])
        }

        /// The brightest pixel within half a point of `x`, `y`.
        func brightest(near x: Double, _ y: Double) -> Int {
            let offsets: [Double] = Array(stride(from: -0.5, through: 0.5, by: 1 / scale))
            var most = 0
            for dx in offsets {
                for dy in offsets {
                    most = max(most, Self.light(at(x + dx, y + dy)))
                }
            }
            return most
        }

        static func light(_ rgb: RGB) -> Int {
            Int(rgb.red) + Int(rgb.green) + Int(rgb.blue)
        }
    }

    static func near(_ found: RGB, _ wanted: RGB, within: Int = 3) -> Bool {
        abs(Int(found.red) - Int(wanted.red)) <= within && abs(Int(found.green) - Int(wanted.green)) <= within && abs(Int(found.blue) - Int(wanted.blue)) <= within
    }

    /// A shell on Sessions with `tabs` tabs, its window on screen so its views draw, its strip
    /// laid across the window's top row as full screen lays it (the strip in the window's own view,
    /// so one drawing holds the band, the tabs and the card), running `direction`.
    static func shell(_ look: Look, tabs: Int, direction: NSUserInterfaceLayoutDirection) throws -> (ShellApp, WorkbenchView) {
        let (shell, bench) = try TitleBarAndMarkTests.bench(tabs: tabs, look: look)
        shell.window.orderFront(nil)
        shell.select(.sessions)
        shell.placeTheStrip(fullScreen: true)
        bench.strip.userInterfaceLayoutDirection = direction
        shell.fitTheStrip(fullScreen: true)
        try #require(shell.window.contentView).layoutSubtreeIfNeeded()
        return (shell, bench)
    }

    /// `view` clicked at its middle as the window would send it the press.
    static func click(_ view: NSView) throws {
        let window = try #require(view.window)
        let at = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        view.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        view.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
    }

    /// A frame in points from the window's top.
    static func fromTop(_ view: NSView, in root: NSView) -> NSRect {
        let frame = view.convert(view.bounds, to: root)
        return root.isFlipped ? frame : NSRect(x: frame.minX, y: root.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Light: the tab and the card are one sheet: under the tab's opening the row they share and the
    /// rows on either side are the card's colour, no line between; the tab's 6 pt top corners stand
    /// on the chrome and its feet curve out into the card's edge. Dark: the card's hairline runs along
    /// the band's foot up to the tab's foot, round the tab, and on, and never under its opening. The
    /// tab stands 33 pt tall on the card, its first one 16 pt past the card's leading edge. No accent
    /// anywhere in the band.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theSelectedTabIsJoinedToTheCard(_ named: (String, Look), _ scale: Double) throws {
        let (name, look) = named
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let (shell, bench) = try Self.shell(look, tabs: 4, direction: direction)
            defer { shell.window.orderOut(nil) }
            let root = try #require(shell.window.contentView), strip = bench.strip, label = "\(name) \(scale)x \(direction == .rightToLeft ? "rtl" : "ltr")"
            try Self.click(strip.tabs[1])
            root.layoutSubtreeIfNeeded()
            #expect(strip.tabs[1].isSelected, "\(label): the click chose no tab")
            let drawn = try Drawn(root, scale: scale), tab = Self.fromTop(strip.tabs[1], in: root), card = Self.fromTop(try #require(shell.thisMac.superview), in: root)
            let foot = ShellApp.bandHeight, chrome = look.chrome, canvas = look.canvas
            #expect(Self.near(drawn.at(Double(card.midX), foot + 10), canvas), "\(label): the drawing is not the window the right way up: the bar over the card is \(drawn.at(Double(card.midX), foot + 10))")
            #expect(abs(Double(tab.height) - TabStrip.band) < 0.5 && abs(Double(tab.maxY) - ShellApp.titleRow) < 0.5 && abs(Double(card.minY) - foot) < 0.5,
                    "\(label): the tab \(tab) does not stand 33 pt tall on the card at \(card.minY)")
            let first = Self.fromTop(strip.tabs[0], in: root)
            let firstIn = direction == .rightToLeft ? Double(card.maxX - first.maxX) : Double(first.minX - card.minX)
            #expect(abs(firstIn - ShellApp.tabsIn) < 0.5, "\(label): the first tab starts \(firstIn) pt past the card's leading edge")
            for x in stride(from: Double(tab.minX) + 1, to: Double(tab.maxX) - 1, by: 1) {
                for y in [foot - 1, foot, foot + 1] {
                    #expect(Self.near(drawn.at(x, y), canvas), "\(label): under the tab's opening at \(x), \(y) the pixel is \(drawn.at(x, y)), not the card's \(canvas)")
                }
            }
            #expect(Self.near(drawn.at(Double(tab.midX), Double(tab.minY) - 1), chrome) && Self.near(drawn.at(Double(tab.minX) + 0.2, Double(tab.minY) + 0.2), chrome),
                    "\(label): above the tab, or at its top corner, is not the chrome")
            for (side, out) in [(Double(tab.minX), -1.0), (Double(tab.maxX), 1.0)] {
                #expect(Self.near(drawn.at(side + out * 2.5, foot - 5.5), chrome), "\(label): above the foot at \(side) is not the chrome")
                #expect(Self.near(drawn.at(side + out * 0.5, foot), canvas), "\(label): the foot at \(side) does not open into the card: \(drawn.at(side + out * 0.5, foot))")
            }
            if let edge = look.cardEdge {
                let line = canvas.blended(toward: edge.rgb, by: edge.alpha)
                let brighter: Int = Drawn.light(chrome) + (Drawn.light(line) - Drawn.light(chrome)) / 2
                for (side, out) in [(Double(tab.minX), -1.0), (Double(tab.maxX), 1.0)] {
                    let inner = side - out * 0.5
                    for y in stride(from: Double(tab.minY) + 7, to: foot - 7, by: 1) {
                        #expect(Self.near(drawn.at(inner, y), line), "\(label): the tab's side at \(side), \(y) is \(drawn.at(inner, y)), not the card's hairline \(line)")
                    }
                    let centre = (x: inner + out * TabButton.foot, y: foot + 0.5 - TabButton.foot)
                    for angle in [0.25, 0.5, 0.75].map({ $0 * Double.pi / 2 }) {
                        let x = centre.x - out * TabButton.foot * cos(angle), y = centre.y + TabButton.foot * sin(angle)
                        #expect(drawn.brightest(near: x, y) >= brighter, "\(label): the hairline breaks round the foot near \(x), \(y)")
                    }
                    let along = side + out * (TabButton.foot + 1)
                    #expect(Self.near(drawn.at(along, foot), line), "\(label): the card's hairline does not run on past the foot at \(along): \(drawn.at(along, foot))")
                }
                for x in stride(from: Double(tab.minX) + 7, to: Double(tab.maxX) - 7, by: 1) {
                    #expect(Self.near(drawn.at(x, Double(tab.minY) + 0.5), line), "\(label): the tab's top at \(x) is \(drawn.at(x, Double(tab.minY) + 0.5)), not the hairline")
                }
                #expect(Self.near(drawn.at(Double(card.minX) + 8, foot + 0.5 / scale), line), "\(label): the card's top edge is not its hairline")
            }
            for x in stride(from: Double(card.minX), to: Double(card.maxX), by: 2) {
                for y in stride(from: 1.0, to: foot, by: 2) {
                    let pixel = drawn.at(x, y)
                    #expect(!Self.near(pixel, look.accent, within: 40), "\(label): the band draws the accent at \(x), \(y)")
                }
            }
        }
    }

    /// Unselected tabs are flat on the chrome with a hairline in the middle of the gap between
    /// neighbours, none beside the selected tab or the one under the pointer; that one shows its
    /// shape at half strength, ending a point short of the card's edge, and its ×.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func flatTabsShowHairlinesAndTheHoveredOneHalfItsShape(_ named: (String, Look), _ scale: Double) throws {
        let (name, look) = named
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let (shell, bench) = try Self.shell(look, tabs: 4, direction: direction)
            defer { shell.window.orderOut(nil) }
            let root = try #require(shell.window.contentView), strip = bench.strip, label = "\(name) \(scale)x \(direction == .rightToLeft ? "rtl" : "ltr")"
            try Self.click(strip.tabs[1])
            root.layoutSubtreeIfNeeded()
            let frames = strip.tabs.map { Self.fromTop($0, in: root) }, middle = Double(frames[2].midY), canvas = look.canvas, chrome = look.chrome
            let rightToLeft = direction == .rightToLeft
            let gapStart: Double = rightToLeft ? Double(frames[3].maxX) : Double(frames[2].maxX)
            let gap: (x: Double, y: Double) = (gapStart + TabRow.gap / 2, middle)
            let before = try Drawn(root, scale: scale), hairline = chrome.blended(toward: look.separatorStrong.rgb, by: look.separatorStrong.alpha)
            func lined(_ drawn: Drawn) -> Bool {
                [gap.x - 0.5, gap.x + 0.5].contains { Self.near(drawn.at($0, gap.y), hairline, within: 6) }
            }
            #expect(strip.dividers.lines.count == 1 && lined(before), "\(label): \(strip.dividers.lines.count) hairlines between the tabs, and none drawn between the third and the fourth")
            for beside in [frames[0], frames[1]] {
                let gapAt: Double = rightToLeft ? Double(beside.minX) - TabRow.gap / 2 : Double(beside.maxX) + TabRow.gap / 2
                let pixel = before.at(gapAt, middle)
                #expect(Self.near(pixel, chrome) || Self.near(pixel, canvas), "\(label): a hairline beside the selected tab at \(gapAt)")
            }
            #expect(Self.near(before.at(Double(frames[3].midX), middle - 12), chrome), "\(label): an unselected tab is not flat on the chrome")
            Hover.put(over: strip.tabs[3], true)
            root.layoutSubtreeIfNeeded()
            let after = try Drawn(root, scale: scale), half = chrome.blended(toward: canvas, by: 0.5), hovered = frames[3]
            #expect(strip.dividers.lines.isEmpty, "\(label): the hairline stayed beside the hovered tab")
            #expect(!strip.tabs[3].close.isHidden, "\(label): the hovered tab shows no ×")
            #expect(Self.near(after.at(Double(hovered.midX), middle - 12), half) && Self.near(after.at(Double(hovered.midX), ShellApp.bandHeight - 2), half),
                    "\(label): the hovered tab's shape is \(after.at(Double(hovered.midX), middle - 12)), not half the card's colour over the chrome, \(half)")
            #expect(!Self.near(after.at(Double(hovered.midX), ShellApp.bandHeight - 0.5 / scale), half, within: 1), "\(label): the hovered tab's shape reaches the card's edge")
            #expect(!lined(after), "\(label): the hairline shows beside the hovered tab")
            Hover.put(over: strip.tabs[3], false)
            root.layoutSubtreeIfNeeded()
            #expect(strip.dividers.lines.count == 1 && strip.tabs[3].close.isHidden && strip.tabs[3].shape.isHidden, "\(label): the pointer gone, the tab kept its hover")
        }
    }

    /// One tab stays shown and joined; the selected tab lies over its neighbours' feet; the title
    /// stays semibold and centred on the band, 2.5 pt under the window buttons' middle; a look change
    /// repaints the shape in place in the new look.
    @Test func oneTabIsShownJoinedAndALookChangeRepaintsIt() throws {
        let (shell, bench) = try Self.shell(.light, tabs: 1, direction: .leftToRight)
        defer { shell.window.orderOut(nil) }
        let strip = bench.strip, tab = try #require(strip.tabs.first)
        #expect(!tab.isHidden && tab.isSelected && !tab.shape.isHidden && tab.outline.isHidden, "one tab is not shown joined")
        #expect(tab.layer?.zPosition == 1, "the selected tab does not lie over its neighbours' feet")
        #expect(tab.label.font == NSFont.systemFont(ofSize: Look.Step.callout.points, weight: .semibold), "the selected title is not semibold")
        #expect(tab.shape.fillColor == NSColor(Look.light.canvas).cgColor && tab.shapeInk.edge == nil)
        let title = tab.convert(tab.label.frame, to: nil), row = Double(shell.window.frame.height) - ShellApp.titleRow / 2
        #expect(abs((row - 2.5) - Double(title.midY)) < 1, "the title's middle is at \(title.midY), not 2.5 pt under the row's \(row)")
        shell.apply(.dark)
        let edge = try #require(Look.dark.cardEdge)
        #expect(strip.tabs.first === tab && tab.shape.fillColor == NSColor(Look.dark.canvas).cgColor && tab.outline.strokeColor == NSColor(edge).cgColor && !tab.outline.isHidden,
                "the look change did not repaint the tab's shape in place")
    }

    /// The least window keeps its squeezed tabs, fade and count: the lane stops at a fading edge and
    /// reaches a foot past one that does not; the fades stop a hairline above the band's foot, so the
    /// card's edge runs under them; the count, + and a needs-you dot on a fade stand in the band's
    /// middle; a tab dragged and let go is placed by its middle, either way.
    @Test func theLeastWindowKeepsItsSqueezedTabsFadeAndCount() throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let strip = TabStrip(look: .light, mono: try LabelFont(directory: LookTests.fonts))
            strip.userInterfaceLayoutDirection = direction
            strip.frame = NSRect(x: 0, y: 0, width: Double(ShellApp.leastFrame.width) - 86, height: ShellApp.titleRow)
            var items = TitleBarAndMarkTests.items(4)
            items[3].mark = .needsYou
            strip.show(items, selected: TabID(1))
            strip.layoutSubtreeIfNeeded()
            let row = strip.row, middle = ShellApp.titleRow - TabStrip.band / 2
            #expect(row.width == TabRow.narrowest && row.scrolls && !strip.count.isHidden && !strip.fades.after.isHidden, "\(direction.rawValue): the least window does not squeeze, fade and count")
            #expect(abs(Double(strip.lane.frame.width) - (row.room + TabButton.foot)) < 0.5, "\(direction.rawValue): the lane is \(strip.lane.frame.width) pt, not the room and the leading foot")
            #expect(abs(Double(strip.fades.after.frame.maxY) - (ShellApp.titleRow - Look.hairline)) < 0.5, "\(direction.rawValue): the fade covers the card's edge")
            #expect(strip.dotsOnTheFades.after && abs(Double(strip.fadeDots.after.frame.midY) - middle) < 0.5, "\(direction.rawValue): the needs-you dot is not on the fade in the band's middle")
            #expect(abs(Double(strip.count.frame.midY) - middle) < 0.5 && abs(Double(strip.add.frame.midY) - middle) < 0.5, "\(direction.rawValue): the count or + is not in the band's middle")
            let first = strip.tabs[0]
            #expect(abs(Double(first.frame.height) - TabStrip.band) < 0.5 && abs(Double(first.frame.minY)) < 0.5, "\(direction.rawValue): the tab \(first.frame) does not stand on the band's foot")
            strip.frame = NSRect(x: 0, y: 0, width: 1000, height: ShellApp.titleRow)
            strip.layoutSubtreeIfNeeded()
            let second = strip.tabs[1]
            var moved: (TabID, Int)?
            strip.onMove = { moved = ($0, $1) }
            let window = NSWindow(contentRect: strip.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.contentView?.addSubview(strip)
            strip.layoutSubtreeIfNeeded()
            let grab = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil), along = direction == .rightToLeft ? -1.0 : 1.0
            for (kind, x) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, along * Double(second.frame.width) * 0.8)] {
                let event = try #require(NSEvent.mouseEvent(with: kind, location: NSPoint(x: Double(grab.x) + x, y: Double(grab.y)), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                kind == .leftMouseDown ? first.mouseDown(with: event) : first.mouseDragged(with: event)
            }
            first.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: grab, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
            #expect(moved?.0 == TabID(1) && moved?.1 == 1, "\(direction.rawValue): the tab dragged past the next one's middle was placed at \(String(describing: moved))")
        }
    }

    /// The rename field reads on the joined tab: a 26 pt pill of the surface ringed in the accent,
    /// in the band's middle, over the tab's shape.
    @Test(arguments: [Look.light, .dark])
    func theRenamePillStandsInTheJoinedTab(_ look: Look) throws {
        let (shell, bench) = try Self.shell(look, tabs: 2, direction: .leftToRight)
        defer { shell.window.orderOut(nil) }
        let tab = try #require(bench.strip.tabs.first { $0.isSelected })
        tab.rename()
        #expect(tab.field != nil && !tab.pill.isHidden && !tab.shape.isHidden, "the rename shows no pill, or hid the tab's shape")
        #expect(tab.pill.borderWidth == 2 && tab.pill.borderColor == NSColor(look.accent).cgColor && tab.pill.backgroundColor == NSColor(look.surface).cgColor, "the pill is not the surface ringed in the accent")
        #expect(abs(Double(tab.pill.frame.height) - 26) < 0.5 && abs(Double(tab.pill.frame.midY) - Double(tab.bounds.midY)) < 0.5, "the pill \(tab.pill.frame) is not 26 pt in the tab's middle")
        tab.endRename()
        #expect(tab.pill.isHidden)
    }
}
