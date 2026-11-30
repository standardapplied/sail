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
/// the strip over the card as the window lays them, drawn by their layer tree off screen; a tab
/// chosen by a click on it and the pointer put over its neighbour.
@MainActor @Suite struct JoinedTabTests {
    init() {
        ExitWatch.install()
    }

    /// A layer drawn at `scale` pixels a point, `shift` points in from the left, read from its top.
    @MainActor struct Drawn {
        let context: CGContext
        let pixels: UnsafeMutablePointer<UInt8>
        let scale: Double
        let width: Int

        init(_ layer: CALayer, size: NSSize, shift: Double, scale: Double) throws {
            let width = Int(Double(size.width) * scale), height = Int(Double(size.height) * scale)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: shift, y: 0)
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

        /// The coverage of the pixel holding the point, 0 to 255.
        func alphaAt(_ x: Double, _ y: Double) -> UInt8 {
            pixels[(Int(y * scale) * width + Int(x * scale)) * 4 + 3]
        }

        /// Whether a coverage is (all but) whole.
        static func alpha(_ coverage: UInt8) -> Bool {
            coverage > 240
        }

        static func light(_ rgb: RGB) -> Int {
            Int(rgb.red) + Int(rgb.green) + Int(rgb.blue)
        }
    }

    static func near(_ found: RGB, _ wanted: RGB, within: Int = 3) -> Bool {
        abs(Int(found.red) - Int(wanted.red)) <= within && abs(Int(found.green) - Int(wanted.green)) <= within && abs(Int(found.blue) - Int(wanted.blue)) <= within
    }

    /// The strip over a stand-in for the card, as the window lays them: the band's chrome, the card
    /// from the title row's last line down in the card's colour with the look's own edge round it,
    /// the strip across the title row, its first tab `tabsIn` past the card's leading edge; a click
    /// on a tab chooses it, as the workbench answers one.
    static func scene(_ look: Look, tabs: Int, direction: NSUserInterfaceLayoutDirection) throws -> (host: NSView, strip: TabStrip, card: NSView) {
        let width = 1000.0, height = 120.0, side = Rail.width + ShellApp.cardMargin
        let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(look.chrome).cgColor
        let card = NSView(frame: NSRect(x: direction == .rightToLeft ? ShellApp.cardMargin : side, y: ShellApp.cardMargin, width: width - side - ShellApp.cardMargin, height: height - ShellApp.bandHeight - ShellApp.cardMargin))
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(look.canvas).cgColor
        card.layer?.cornerRadius = Look.contentRadius
        host.addSubview(card)
        CardEdge(look: look).place(around: card, in: host)
        let strip = TabStrip(look: look, mono: try LabelFont(directory: LookTests.fonts))
        strip.userInterfaceLayoutDirection = direction
        strip.frame = NSRect(x: 0, y: height - ShellApp.titleRow, width: width, height: ShellApp.titleRow)
        strip.leading = (direction == .rightToLeft ? width - Double(card.frame.maxX) : Double(card.frame.minX)) + ShellApp.tabsIn
        host.addSubview(strip)
        let items = (1 ... tabs).map { TabStrip.Item(id: TabID($0), title: "tab \($0)", zoomed: false) }
        strip.onSelect = { [weak strip] id in strip?.show(items, selected: id) }
        strip.show(items, selected: TabID(1))
        host.layoutSubtreeIfNeeded()
        return (host, strip, card)
    }

    /// `view` clicked at its middle as the window would send it the press.
    static func click(_ view: NSView) throws {
        let at = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), number = view.window?.windowNumber ?? 0
        view.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        view.mouseUp(with: try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: at, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
    }

    /// A frame in points from the window's top.
    static func fromTop(_ view: NSView, in root: NSView) -> NSRect {
        let frame = view.convert(view.bounds, to: root)
        return root.isFlipped ? frame : NSRect(x: frame.minX, y: root.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// The tab's own layers drawn at `scale`, a foot of room each side, read from the top left of
    /// that room; off screen AppKit puts no view's layer in its window's tree, but the tab's shape and
    /// outline are its own layer's sublayers, so they draw.
    static func drawn(_ tab: TabButton, scale: Double) throws -> Drawn {
        let size = NSSize(width: Double(tab.bounds.width) + 2 * TabButton.foot, height: Double(tab.bounds.height))
        return try Drawn(try #require(tab.layer), size: size, shift: TabButton.foot, scale: scale)
    }

    /// The selected tab, chosen by a click on it: the card's colour all along its foot, feet and all,
    /// so nothing lies between it and the card; its 6 pt top corners and the room above its feet left
    /// to the chrome. Dark: the card's hairline traced up its sides, round its top and down its feet
    /// to the foot's line at its ends, and never along its opening. It stands 33 pt tall on the band's
    /// foot, the first tab 16 pt past the card's leading edge. Both looks, both directions, 1x and 2x.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theSelectedTabIsJoinedToTheCard(_ named: (String, Look), _ scale: Double) throws {
        let (name, look) = named
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let (root, strip, cardView) = try Self.scene(look, tabs: 4, direction: direction)
            let label = "\(name) \(scale)x \(direction == .rightToLeft ? "rtl" : "ltr")"
            try Self.click(strip.tabs[1])
            root.layoutSubtreeIfNeeded()
            let tab = strip.tabs[1], frame = Self.fromTop(tab, in: root), card = Self.fromTop(cardView, in: root), first = Self.fromTop(strip.tabs[0], in: root)
            #expect(tab.isSelected && !strip.tabs[0].isSelected, "\(label): the click chose no tab")
            #expect(abs(Double(frame.height) - TabStrip.band) < 0.5 && abs(Double(frame.maxY) - ShellApp.titleRow) < 0.5 && abs(Double(card.minY) - ShellApp.bandHeight) < 0.5,
                    "\(label): the tab \(frame) does not stand 33 pt tall on the card at \(card.minY)")
            let firstIn = direction == .rightToLeft ? Double(card.maxX - first.maxX) : Double(first.minX - card.minX)
            #expect(abs(firstIn - ShellApp.tabsIn) < 0.5, "\(label): the first tab starts \(firstIn) pt past the card's leading edge")
            let drawn = try Self.drawn(tab, scale: scale), width = Double(tab.bounds.width), height = Double(tab.bounds.height), foot = TabButton.foot
            let canvas = look.canvas, bottom = height - 0.5 / scale
            #expect(Drawn.alpha(drawn.alphaAt(foot + width / 4, height / 2)) && Self.near(drawn.at(foot + width / 4, height / 2), canvas), "\(label): the tab is not the card's colour")
            for x in stride(from: 0.5 / scale, to: width + 2 * foot, by: 1) {
                let pixel = drawn.at(x, bottom), inside = x > foot + 1 && x < foot + width - 1
                #expect(!inside || Self.near(pixel, canvas), "\(label): along the tab's opening at \(x) the pixel is \(pixel), not the card's \(canvas): a line between tab and card")
                #expect(Drawn.alpha(drawn.alphaAt(x, bottom)), "\(label): the tab's foot at \(x) does not reach the card's edge")
            }
            #expect(!Drawn.alpha(drawn.alphaAt(foot + 0.2, 0.2)) && !Drawn.alpha(drawn.alphaAt(foot + width - 0.2, 0.2)), "\(label): the tab's top corners are square")
            #expect(!Drawn.alpha(drawn.alphaAt(foot - 2.5, height - 5.5)) && !Drawn.alpha(drawn.alphaAt(foot + width + 2.5, height - 5.5)), "\(label): the chrome above a foot is covered")
            #expect(look.cardEdge != nil || Self.near(drawn.at(foot - 0.5, bottom), canvas), "\(label): the foot is not the card's colour")
            if let edge = look.cardEdge {
                let line = canvas.blended(toward: edge.rgb, by: edge.alpha)
                for (side, out) in [(foot, -1.0), (foot + width, 1.0)] {
                    let inner = side - out * 0.5
                    for y in stride(from: 7.0, to: height - 7, by: 1) {
                        #expect(Self.near(drawn.at(inner, y), line), "\(label): the tab's side at \(side), \(y) is \(drawn.at(inner, y)), not the card's hairline \(line)")
                    }
                    let centre = (x: inner + out * foot, y: height - 0.5 - foot)
                    for angle in [0.25, 0.5, 0.75].map({ $0 * Double.pi / 2 }) {
                        let x = centre.x - out * foot * cos(angle), y = centre.y + foot * sin(angle)
                        #expect(drawn.brightest(near: x, y) >= Drawn.light(line) - 12, "\(label): the hairline breaks round the foot near \(x), \(y)")
                    }
                    let end = out < 0 ? 0.25 : width + 2 * foot - 0.25
                    #expect(Self.near(drawn.at(end, bottom), line, within: 8), "\(label): the hairline does not reach the foot's line at the shape's end: \(drawn.at(end, bottom))")
                }
                for x in stride(from: foot + 7, to: foot + width - 7, by: 1) {
                    #expect(Self.near(drawn.at(x, 0.5 / scale), line), "\(label): the tab's top at \(x) is \(drawn.at(x, 0.5 / scale)), not the hairline")
                }
            }
            let marks = strip.tabs.flatMap(\.drawnMarks)
            #expect(!marks.contains(.accentLine) && !marks.contains(.accentFill) && !marks.contains(.accentTint), "\(label): the strip draws the accent: \(marks)")
        }
    }

    /// Unselected tabs are flat with a hairline in the middle of the gap between neighbours, on whole
    /// pixels, none beside the selected tab or the one under the pointer; that one shows its shape at
    /// half strength, a point short of the card's edge, and its ×; the pointer gone, all is as it was.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func flatTabsShowHairlinesAndTheHoveredOneHalfItsShape(_ named: (String, Look), _ scale: Double) throws {
        let (name, look) = named
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let (root, strip, _) = try Self.scene(look, tabs: 4, direction: direction)
            let label = "\(name) \(scale)x \(direction == .rightToLeft ? "rtl" : "ltr")"
            try Self.click(strip.tabs[1])
            root.layoutSubtreeIfNeeded()
            let rightToLeft = direction == .rightToLeft, third = strip.tabs[2].frame, fourth = strip.tabs[3].frame
            let gapStart: Double = rightToLeft ? Double(fourth.maxX) : Double(third.maxX)
            let line = try #require(strip.dividers.lines.first, "\(label): no hairline between the third and the fourth tab")
            #expect(strip.dividers.lines.count == 1, "\(label): \(strip.dividers.lines.count) hairlines, not the one between the third and fourth tabs")
            #expect(Double(line.minX) >= gapStart && Double(line.maxX) <= gapStart + TabRow.gap && abs(Double(line.width) - Look.hairline) < 0.01 && abs(Double(line.height) - TabDividers.height) < 0.01,
                    "\(label): the hairline \(line) is not 1 by 16 pt in the gap from \(gapStart)")
            #expect(abs(Double(line.midY) - Double(third.midY)) < 1 && Double(line.minX) == Double(line.minX).rounded(), "\(label): the hairline \(line) is off the band's middle or off whole pixels")
            #expect(strip.dividers.layer.flatMap { ($0 as? CAShapeLayer)?.fillColor } == NSColor(look.separatorStrong).cgColor, "\(label): the hairline is not the strong separator")
            #expect(strip.tabs[3].shape.isHidden && strip.tabs[0].shape.isHidden, "\(label): an unselected tab is not flat")
            Hover.put(over: strip.tabs[3], true)
            root.layoutSubtreeIfNeeded()
            let hovered = strip.tabs[3], drawn = try Self.drawn(hovered, scale: scale), half = look.chrome.blended(toward: look.canvas, by: 0.5)
            let width = Double(hovered.bounds.width), height = Double(hovered.bounds.height)
            #expect(strip.dividers.lines.isEmpty, "\(label): the hairline stayed beside the hovered tab")
            #expect(!hovered.close.isHidden, "\(label): the hovered tab shows no ×")
            #expect(Self.near(drawn.at(TabButton.foot + width / 4, height / 2), half) && Self.near(drawn.at(TabButton.foot + width / 4, height - 1.5), half),
                    "\(label): the hovered tab's shape is \(drawn.at(TabButton.foot + width / 4, height / 2)), not half the card's colour over the chrome, \(half)")
            #expect(!Drawn.alpha(drawn.alphaAt(TabButton.foot + width / 2, height - 0.5 / scale)), "\(label): the hovered tab's shape reaches the card's edge")
            Hover.put(over: strip.tabs[3], false)
            root.layoutSubtreeIfNeeded()
            #expect(strip.dividers.lines.count == 1 && strip.tabs[3].close.isHidden && strip.tabs[3].shape.isHidden, "\(label): the pointer gone, the tab kept its hover")
        }
    }

    /// One tab stays shown and joined; the selected tab lies over its neighbours' feet; the title
    /// stays semibold and centred on the band, 2.5 pt under the title row's middle, where the window
    /// buttons stand; a look change repaints the shape in place in the new look.
    @Test func oneTabIsShownJoinedAndALookChangeRepaintsIt() throws {
        let (_, strip, _) = try Self.scene(.light, tabs: 1, direction: .leftToRight)
        let tab = try #require(strip.tabs.first)
        #expect(!tab.isHidden && tab.isSelected && !tab.shape.isHidden && tab.outline.isHidden, "one tab is not shown joined")
        #expect(tab.layer?.zPosition == 1, "the selected tab does not lie over its neighbours' feet")
        #expect(tab.label.font == NSFont.systemFont(ofSize: Look.Step.callout.points, weight: .semibold), "the selected title is not semibold")
        #expect(tab.shape.fillColor == NSColor(Look.light.canvas).cgColor && tab.shapeInk.edge == nil)
        let title = strip.convert(tab.label.frame, from: tab)
        #expect(abs(Double(title.midY) - (ShellApp.titleRow / 2 + 2.5)) < 1, "the title's middle is \(title.midY) pt down, not 2.5 pt under the row's middle")
        strip.look = .dark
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
}
