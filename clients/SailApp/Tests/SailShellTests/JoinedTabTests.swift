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

    /// A window never shown whose backing holds `scale` pixels a point, whatever the Mac's screens:
    /// a view in it is laid out and drawn on that scale's pixels, as on a display of that scale (CI's
    /// runner has a 1x display, the build Macs 2x ones).
    final class ScaledWindow: NSWindow {
        private let scale: CGFloat

        init(scale: Double) {
            self.scale = scale
            super.init(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 200), styleMask: .borderless, backing: .buffered, defer: true)
        }

        override var backingScaleFactor: CGFloat {
            scale
        }
    }

    /// A layer drawn on `ground` over its bottom point's row `row` (the card's top edge under the
    /// strip), at `scale` pixels a point, `shift` points in from the left, read from its top; with
    /// `within`, cut to that span of points from the left, as the title bar cuts the strip.
    @MainActor struct Drawn {
        let context: CGContext
        let pixels: UnsafeMutablePointer<UInt8>
        let scale: Double
        let width: Int

        init(_ layer: CALayer, size: NSSize, shift: Double, scale: Double, ground: RGB, row: RGB, within: ClosedRange<Double>? = nil) throws {
            let width = Int(Double(size.width) * scale), height = Int(Double(size.height) * scale)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(NSColor(Tint(ground)).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(NSColor(Tint(row)).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: Double(width), height: Look.hairline * scale))
            context.scaleBy(x: scale, y: scale)
            if let within { context.clip(to: CGRect(x: within.lowerBound, y: 0, width: within.upperBound - within.lowerBound, height: Double(size.height))) }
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

        static func light(_ rgb: RGB) -> Int {
            Int(rgb.red) + Int(rgb.green) + Int(rgb.blue)
        }
    }

    /// How far `found` lies from `from` toward `to`, by the sum of its channels: 0 at `from`, 1 at `to`.
    static func share(_ found: RGB, from: RGB, to: RGB) -> Double {
        Double(Drawn.light(found) - Drawn.light(from)) / Double(Drawn.light(to) - Drawn.light(from))
    }

    /// Each of `found`'s channels within 2 of the range between `one` and `other`'s.
    static func between(_ found: RGB, _ one: RGB, _ other: RGB) -> Bool {
        [(found.red, one.red, other.red), (found.green, one.green, other.green), (found.blue, one.blue, other.blue)].allSatisfy { value, a, b in
            (Int(min(a, b)) - 2 ... Int(max(a, b)) + 2).contains(Int(value))
        }
    }

    /// The card's top edge as the window draws it under the strip: its canvas, or the canvas under
    /// the look's hairline where the card has one.
    static func cardsTopRow(_ look: Look) -> RGB {
        look.cardEdge.map { look.canvas.blended(toward: $0.rgb, by: $0.alpha) } ?? look.canvas
    }

    static func near(_ found: RGB, _ wanted: RGB, within: Int = 3) -> Bool {
        abs(Int(found.red) - Int(wanted.red)) <= within && abs(Int(found.green) - Int(wanted.green)) <= within && abs(Int(found.blue) - Int(wanted.blue)) <= within
    }

    /// Whether a channel of `found` is more than `by` above `than`'s.
    static func brighter(_ found: RGB, than: RGB, by: Int) -> Bool {
        Int(found.red) > Int(than.red) + by || Int(found.green) > Int(than.green) + by || Int(found.blue) > Int(than.blue) + by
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
        card.layer?.cornerRadius = Look.Corner.control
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

    /// The tab's own layers drawn on the chrome over the card's top edge, its bottom row, at
    /// `scale`, a foot of room each side, read from the top left of that room; off screen AppKit
    /// puts no view's layer in its window's tree, but the tab's shape and outline are its own
    /// layer's sublayers, so they draw.
    static func drawn(_ tab: TabButton, scale: Double) throws -> Drawn {
        let size = NSSize(width: Double(tab.bounds.width) + 2 * TabButton.foot, height: Double(tab.bounds.height))
        return try Drawn(try #require(tab.layer), size: size, shift: TabButton.foot, scale: scale, ground: tab.look.chrome, row: Self.cardsTopRow(tab.look))
    }

    /// The selected tab, chosen by a click on it: the card's colour all along its foot, feet and all,
    /// so nothing lies between it and the card; its 6 pt top corners and the room above its feet left
    /// to the chrome. Light: each foot curves 6 pt out to the card's top and ends there tangent, as
    /// the page draws it. Dark: the card's hairline traced up its sides, round its top and down its
    /// feet into the card's own hairline, which alone draws the card's top row, one colour through
    /// the feet, never along its opening; nothing in a foot brighter than that hairline, as it would
    /// be where the outline lay over the chrome. It stands 2 pt under the row's top on the band's foot, the first tab 16 pt
    /// past the card's leading edge. Both looks, both directions, 1x and 2x.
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
            #expect(abs(Double(frame.height) - 36) < 0.5 && abs(Double(frame.maxY) - ShellApp.titleRow) < 0.5 && abs(Double(card.minY) - ShellApp.bandHeight) < 0.5,
                    "\(label): the tab \(frame) does not stand 36 pt tall on the card at \(card.minY)")
            let firstIn = direction == .rightToLeft ? Double(card.maxX - first.maxX) : Double(first.minX - card.minX)
            #expect(abs(firstIn - ShellApp.tabsIn) < 0.5, "\(label): the first tab starts \(firstIn) pt past the card's leading edge")
            let drawn = try Self.drawn(tab, scale: scale), width = Double(tab.bounds.width), height = Double(tab.bounds.height), foot = TabButton.foot
            let canvas = look.canvas, chrome = look.chrome, bottom = height - 0.5 / scale, above = bottom - Look.hairline
            #expect(Self.near(drawn.at(foot + width / 4, height / 2), canvas), "\(label): the tab is \(drawn.at(foot + width / 4, height / 2)), not the card's colour")
            for x in stride(from: foot + 1, to: foot + width - 1, by: 1) {
                #expect(Self.near(drawn.at(x, bottom), canvas), "\(label): along the tab's opening at \(x) the pixel is \(drawn.at(x, bottom)), not the card's \(canvas): a line between tab and card")
            }
            if look.cardEdge == nil {
                for x in [foot - 2.5, foot - 0.5, foot + width + 0.5, foot + width + 2.5] {
                    #expect(Self.near(drawn.at(x, above), canvas), "\(label): the foot at \(x) does not curve into the card's edge: \(drawn.at(x, above))")
                }
                for (reach, end) in [(foot - 4.25, foot - 5.75), (foot + width + 4.25, foot + width + 5.75)] {
                    let reached = Self.share(drawn.at(reach, above), from: chrome, to: canvas), ended = Self.share(drawn.at(end, above), from: chrome, to: canvas)
                    #expect(reached >= 0.1 && ended <= 0.2, "\(label): over the card's top the foot is \(reached) of the card's colour 4 to 4.5 pt out and \(ended) at its end, not 6 pt wide and ending smoothly")
                }
            }
            for (x, y) in [(foot + 0.2, 0.2), (foot + width - 0.2, 0.2), (foot - 2.5, height - 5.5), (foot + width + 2.5, height - 5.5)] {
                #expect(Self.near(drawn.at(x, y), chrome), "\(label): at \(x), \(y), a top corner or above a foot, the pixel is \(drawn.at(x, y)), not the chrome")
            }
            if let edge = look.cardEdge {
                let line = canvas.blended(toward: edge.rgb, by: edge.alpha), lit = Drawn.light(chrome) + (Drawn.light(line) - Drawn.light(chrome)) / 2
                for (side, out) in [(foot, -1.0), (foot + width, 1.0)] {
                    let inner = side - out * 0.5
                    for y in stride(from: 7.0, to: height - 7, by: 1) {
                        #expect(Self.near(drawn.at(inner, y), line), "\(label): the tab's side at \(side), \(y) is \(drawn.at(inner, y)), not the card's hairline \(line)")
                    }
                    let centre = (x: side + out * foot, y: height - foot), traced = foot + 0.5
                    for angle in [0.15, 0.3, 0.45].map({ $0 * Double.pi / 2 }) {
                        let x = centre.x - out * traced * cos(angle), y = centre.y + traced * sin(angle)
                        #expect(drawn.brightest(near: x, y) >= lit, "\(label): the hairline breaks round the foot near \(x), \(y)")
                    }
                    for dx in stride(from: 0.5 / scale, to: foot, by: 1 / scale) {
                        for dy in stride(from: 0.5 / scale, to: foot, by: 1 / scale) where Self.brighter(drawn.at(side + out * dx, height - dy), than: line, by: 2) {
                            Issue.record("\(label): in the foot at \(side + out * dx), \(height - dy) the pixel is \(drawn.at(side + out * dx, height - dy)), brighter than the card's hairline \(line): the outline lies over the chrome")
                        }
                    }
                    let end = out < 0 ? 0.25 : width + 2 * foot - 0.25
                    #expect(Self.near(drawn.at(end, bottom), line), "\(label): at the foot's end the card's hairline is \(drawn.at(end, bottom)), not the one hairline \(line)")
                }
                for x in stride(from: 0.5 / scale, to: width + 2 * foot, by: 1 / scale) where !Self.between(drawn.at(x, bottom), canvas, line) {
                    Issue.record("\(label): on the card's hairline row at \(x) the pixel is \(drawn.at(x, bottom)), not between the card's \(canvas) and its hairline \(line): the tab's outline lies over the card's hairline")
                }
                for x in stride(from: foot + 7, to: foot + width - 7, by: 1) {
                    #expect(Self.near(drawn.at(x, 0.5 / scale), line), "\(label): the tab's top at \(x) is \(drawn.at(x, 0.5 / scale)), not the hairline")
                }
            }
            let marks = strip.tabs.flatMap(\.drawnMarks)
            #expect(!marks.contains(.accentLine) && !marks.contains(.accentFill) && !marks.contains(.accentTint), "\(label): the strip draws the accent: \(marks)")
        }
    }

    /// The first tab's foot on the window buttons' side stands whole in the title bar, which cuts
    /// the strip at the frame `stripFit` gives it: right to left with the buttons on the right (CI's
    /// window), and left to right where AppKit starts the accessory 9 pt after the buttons (the
    /// owner's Pro). The tab is drawn as the window draws it, cut to the strip and its lane, on the
    /// chrome over the card's top row; on the row just above the card, half a point past the tab's
    /// side, its foot, not the chrome, and in light 3.5 pt past it too; in dark, whose foot above the
    /// card is a pixel or two wide, the card's top row 2.5 pt past the side the tab's colour ramping
    /// over it, not the plain hairline; 6.5 pt out, the chrome. So a strip ending a point or five
    /// past the tab cannot pass. Both looks, 1x and 2x.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theFirstTabsFootBesideTheButtonsIsWhole(_ named: (String, Look), _ scale: Double) throws {
        let (name, look) = named, width = 1024.0, foot = TabButton.foot
        let windows = [
            (NSUserInterfaceLayoutDirection.rightToLeft, NSRect(x: 2, y: 2, width: 960, height: 600), NSRect(x: 958, y: 12, width: 54, height: 14), 0.0),
            (.leftToRight, NSRect(x: 62, y: 2, width: 960, height: 600), NSRect(x: 12, y: 12, width: 54, height: 14), 81.0),
        ]
        for (direction, card, buttons, start) in windows {
            let rightToLeft = direction == .rightToLeft, label = "\(name) \(scale)x \(rightToLeft ? "rtl" : "ltr, the accessory at \(start)")"
            let fit = ShellApp.stripFit(card: card, buttons: buttons, start: start, width: width, rightToLeft: rightToLeft)
            let strip = TabStrip(look: look, mono: try LabelFont(directory: LookTests.fonts))
            strip.userInterfaceLayoutDirection = direction
            strip.frame = NSRect(x: start, y: 0, width: fit.end - start, height: ShellApp.titleRow)
            strip.leading = fit.leading
            strip.show(TitleBarAndMarkTests.items(4), selected: TabID(1))
            strip.layoutSubtreeIfNeeded()
            let tab = try #require(strip.tabs.first), placed = start + Double(strip.lane.frame.minX) + Double(tab.frame.minX)
            let cut = max(start, start + Double(strip.lane.frame.minX)) ... min(fit.end, start + Double(strip.lane.frame.maxX))
            let drawn = try Drawn(try #require(tab.layer), size: NSSize(width: width, height: tab.bounds.height), shift: placed, scale: scale, ground: look.chrome, row: Self.cardsTopRow(look), within: cut)
            let side = rightToLeft ? placed + Double(tab.bounds.width) : placed, out = rightToLeft ? 1.0 : -1.0, above = Double(tab.bounds.height) - Look.hairline - 0.5 / scale
            let reached = drawn.at(side + out * 0.5, above), past = drawn.at(side + out * (foot + 0.5), above)
            #expect(!Self.near(reached, look.chrome, within: 4), "\(label): half a point past the first tab's side at \(side) the title bar draws the chrome \(reached), not its foot: the strip, \(start)–\(fit.end), cuts it")
            #expect(Self.near(past, look.chrome, within: 4), "\(label): 6.5 pt past the first tab's side the pixel is \(past), not the chrome")
            if look.cardEdge == nil {
                let inFoot = drawn.at(side + out * 3.5, above)
                #expect(!Self.near(inFoot, look.chrome, within: 4), "\(label): 3.5 pt past the first tab's side the title bar draws the chrome \(inFoot), not its foot: the strip, \(start)–\(fit.end), cuts it")
            } else {
                let onTheRow = drawn.at(side + out * 2.5, Double(tab.bounds.height) - 0.5 / scale)
                #expect(!Self.near(onTheRow, Self.cardsTopRow(look), within: 4), "\(label): 2.5 pt past the first tab's side the card's top row is its plain hairline \(onTheRow), not the foot over it: the strip, \(start)–\(fit.end), cuts it")
            }
        }
    }

    /// Unselected tabs are flat with a hairline in the middle of the gap between neighbours, on whole
    /// pixels, none beside the selected tab or the one under the pointer; that one shows its shape at
    /// half strength, never over the card's top edge, and its ×; in light a point of chrome stays
    /// between the shape and the card, as the page draws it, so a hovered tab never reads as joined.
    /// The pointer gone, all is as it was.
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
            let hovered = strip.tabs[3], drawn = try Self.drawn(hovered, scale: scale), half = look.chrome.blended(toward: look.fillHover.rgb, by: look.fillHover.alpha)
            let width = Double(hovered.bounds.width), height = Double(hovered.bounds.height), x = TabButton.foot + width / 4
            let gap = look.cardEdge == nil ? Look.hairline : 0, justAbove = height - Look.hairline - 0.5 / scale
            #expect(strip.dividers.lines.isEmpty, "\(label): the hairline stayed beside the hovered tab")
            #expect(!hovered.close.isHidden, "\(label): the hovered tab shows no ×")
            #expect(Self.near(drawn.at(x, height / 2), half) && Self.near(drawn.at(x, height - gap - 1.5), half),
                    "\(label): the hovered tab's shape is \(drawn.at(x, height / 2)), not half the card's colour over the chrome, \(half)")
            #expect(Self.near(drawn.at(x, justAbove), gap > 0 ? look.chrome : half), "\(label): just above the card the hovered tab draws \(drawn.at(x, justAbove)), not \(gap > 0 ? "a point of chrome" : "its shape")")
            #expect(Self.near(drawn.at(x, height - 0.5 / scale), Self.cardsTopRow(look)), "\(label): the hovered tab's shape reaches over the card's edge: \(drawn.at(x, height - 0.5 / scale))")
            Hover.put(over: strip.tabs[3], false)
            root.layoutSubtreeIfNeeded()
            #expect(strip.dividers.lines.count == 1 && strip.tabs[3].close.isHidden && strip.tabs[3].shape.isHidden, "\(label): the pointer gone, the tab kept its hover")
        }
    }

    /// A tab under a fade is hidden by it, so no hairline stands beside it: hairlines stand only
    /// between tabs shown whole, with the first of twelve selected (the trailing edge fading) and the
    /// last (the leading one), both directions.
    @Test func hairlinesStandOnlyBetweenTabsShownWhole() throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            for selected in [1, 12] {
                let strip = try TitleBarAndMarkTests.shown(12, selected: selected)
                strip.userInterfaceLayoutDirection = direction
                strip.layoutSubtreeIfNeeded()
                let row = strip.row, label = "\(direction == .rightToLeft ? "rtl" : "ltr"), tab \(selected) selected"
                let whole = strip.tabs.indices.filter(row.shows), faded = strip.tabs.filter { tab in !tab.isHidden && !whole.contains { strip.tabs[$0] === tab } }
                try #require(!faded.isEmpty, "\(label): no tab lies under a fade")
                let wanted = zip(whole, whole.dropFirst()).filter { !strip.tabs[$0.0].isSelected && !strip.tabs[$0.1].isSelected }.count
                #expect(strip.dividers.lines.count == wanted, "\(label): \(strip.dividers.lines.count) hairlines, not the \(wanted) between the tabs shown whole")
                for line in strip.dividers.lines where faded.contains(where: { $0.frame.insetBy(dx: -TabRow.gap, dy: 0).intersects(line) }) {
                    Issue.record("\(label): the hairline at \(line.minX) stands beside a tab under the fade")
                }
            }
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
        #expect(abs(Double(tab.pill.frame.minX) - 4) < 0.01 && abs(Double(tab.pill.frame.maxX) - (Double(tab.bounds.width) - 4)) < 0.01, "the rename's pill \(tab.pill.frame) is not 4 pt in from the tab's sides")
        let title = strip.convert(tab.label.frame, from: tab)
        #expect(abs(Double(title.midY) - (ShellApp.titleRow / 2 + 1)) < 1, "the title's middle is \(title.midY) pt down, not 1 pt under the row's middle")
        strip.look = .dark
        let edge = try #require(Look.dark.cardEdge)
        #expect(strip.tabs.first === tab && tab.shape.fillColor == NSColor(Look.dark.canvas).cgColor && tab.outline.fillColor == NSColor(edge).cgColor && !tab.outline.isHidden,
                "the look change did not repaint the tab's shape in place")
    }

    /// The count's dot is for a tab that needs you out of sight: at the least window, the count shown
    /// and the tab that needs you in view, the count has no dot, either way.
    @Test func theCountHasNoDotForATabThatNeedsYouInView() throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let strip = TabStrip(look: .light, mono: try LabelFont(directory: LookTests.fonts))
            strip.userInterfaceLayoutDirection = direction
            strip.frame = NSRect(x: 0, y: 0, width: Double(ShellApp.leastFrame.width) - 86, height: ShellApp.titleRow)
            var items = TitleBarAndMarkTests.items(4)
            items[0].mark = .needsYou
            strip.show(items, selected: TabID(1))
            strip.layoutSubtreeIfNeeded()
            let row = strip.row
            #expect(!strip.count.isHidden && row.first == 0 && row.shown < items.count, "\(direction.rawValue): the needs-you tab is not in view beside a shown count: \(row.first) + \(row.shown)")
            #expect(!strip.needsYouHidden && !strip.count.attributedTitle.containsAttachments, "\(direction.rawValue): the count has a dot for a tab in view")
        }
    }

    /// The count's needs-you dot comes before its number, never in its place: with the dot, one digit
    /// to three, the count's box holds the dot, the number and the chevron whole, either way.
    @Test func theCountKeepsItsNumberBesideItsDot() throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            for tabs in [4, 100] {
                let strip = TabStrip(look: .light, mono: try LabelFont(directory: LookTests.fonts))
                strip.userInterfaceLayoutDirection = direction
                strip.frame = NSRect(x: 0, y: 0, width: Double(ShellApp.leastFrame.width) - 86, height: ShellApp.titleRow)
                var items = TitleBarAndMarkTests.items(tabs)
                items[tabs - 1].mark = .needsYou
                strip.show(items, selected: TabID(1))
                strip.layoutSubtreeIfNeeded()
                let title = strip.count.attributedTitle
                #expect(strip.needsYouHidden && title.containsAttachments && title.string.hasSuffix(String(tabs)), "\(direction.rawValue), \(tabs) tabs: the count is not its dot and number")
                #expect(strip.count.intrinsicContentSize.width <= strip.count.frame.width,
                        "\(direction.rawValue), \(tabs) tabs: the count's dot, number and chevron need \(strip.count.intrinsicContentSize.width) pt, its box is \(strip.count.frame.width) pt")
            }
        }
    }

    /// T7: with no tab that needs you out of sight the count's box is 40 pt and the tabs keep the
    /// strip less a 48 pt count, as before the dot; while one is, the box is 55 pt for the dot and
    /// three digits, and the tabs give up those 15 pt; that tab chosen and scrolled into view takes
    /// the dot and the 15 pt away again. At the least window and CI's 1024 pt one, both directions.
    @Test func theCountIsWiderOnlyForItsDot() throws {
        let mono = try LabelFont(directory: LookTests.fonts)
        for (window, tabs) in [(Double(ShellApp.leastFrame.width), 4), (1024, 12)] {
            for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
                let strip = TabStrip(look: .light, mono: mono), label = "\(window) pt, \(direction == .rightToLeft ? "right to left" : "left to right")"
                strip.userInterfaceLayoutDirection = direction
                strip.frame = NSRect(x: 0, y: 0, width: window - 86, height: ShellApp.titleRow)
                var items = TitleBarAndMarkTests.items(tabs)
                strip.show(items, selected: TabID(1))
                strip.layoutSubtreeIfNeeded()
                let plain = Double(window - 86) - strip.leading - TabRow.addSide - TabRow.stretch - 2 * TabRow.gap - 48
                #expect(!strip.needsYouHidden && strip.count.frame.width == 40 && strip.row.room == plain, "\(label): with no dot the count is \(strip.count.frame.width) pt, the tabs' room \(strip.row.room) pt, not \(plain)")
                items[tabs - 1].mark = .needsYou
                strip.show(items, selected: TabID(1))
                strip.layoutSubtreeIfNeeded()
                #expect(strip.needsYouHidden && strip.count.frame.width == 55 && strip.row.room == plain - 15, "\(label): with the dot the count is \(strip.count.frame.width) pt, the tabs' room \(strip.row.room) pt")
                strip.show(items, selected: TabID(tabs))
                strip.layoutSubtreeIfNeeded()
                #expect(strip.tabs[tabs - 1].isHidden == false && !strip.needsYouHidden && strip.count.frame.width == 40 && strip.row.room == plain,
                        "\(label): the tab that needs you in view, the count is \(strip.count.frame.width) pt, the tabs' room \(strip.row.room) pt")
            }
        }
    }

    /// A hidden tab starting or ceasing to need you never slides the selected tab out of view. In
    /// CI's 1024 pt window (the strip from x 72, its first tab 78 pt in) an edge holds six tabs
    /// beside the plain count and five beside the dot's, so the wider count, from where the strip
    /// stood, would put the sixth under the fade: the strip brings the selected tab back as for a
    /// width change. Eight tabs: the sixth selected at the start and the seventh or eighth needing
    /// you, the third selected at the end and the first needing you, then the dot going away; both
    /// directions.
    @Test func aTabStartingToNeedYouKeepsTheSelectedTabInView() throws {
        let mono = try LabelFont(directory: LookTests.fonts), start = 72.0
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            for (selected, from, needing) in [(5, 0, 6), (5, 0, 7), (2, 7, 0)] {
                let strip = TabStrip(look: .light, mono: mono)
                let label = "\(direction == .rightToLeft ? "right to left" : "left to right"), tab \(selected) selected from \(from), tab \(needing) needing you"
                strip.userInterfaceLayoutDirection = direction
                strip.frame = NSRect(x: 0, y: 0, width: 1024 - start, height: ShellApp.titleRow)
                strip.leading = Rail.width + ShellApp.cardMargin + ShellApp.tabsIn - start
                var items = TitleBarAndMarkTests.items(8)
                for chosen in [from, selected] {
                    strip.show(items, selected: items[chosen].id)
                    strip.layoutSubtreeIfNeeded()
                }
                let before = TitleBarAndMarkTests.visible(strip)
                #expect(before.count == 6 && before.contains(selected), "\(label): before the mark \(before) show")
                items[needing].mark = .needsYou
                strip.show(items, selected: items[selected].id)
                strip.layoutSubtreeIfNeeded()
                let marked = TitleBarAndMarkTests.visible(strip)
                #expect(strip.needsYouHidden && marked.contains(selected), "\(label): with the dot \(marked) show, the dot \(strip.needsYouHidden)")
                items[needing].mark = .none
                strip.show(items, selected: items[selected].id)
                strip.layoutSubtreeIfNeeded()
                let after = TitleBarAndMarkTests.visible(strip)
                #expect(!strip.needsYouHidden && after.contains(selected), "\(label): the dot gone, \(after) show, the dot \(strip.needsYouHidden)")
            }
        }
    }

    /// T7: the needs-you dot stands 6 pt before the count's number, as the page draws it, drawn and
    /// measured: on the count in a window of 1 and of 2 pixels a point, drawn offscreen at 4 pixels
    /// a point, from the dot's core (its error ink, whole) to the number's nearest ink is 6 pt and
    /// the digit's own side bearing, within half a point, and the dot is on the number's leading
    /// side; both looks, both directions, two and three digits.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theCountsDotStandsSixPointsBeforeItsNumber(_ named: (String, Look), _ scale: Double) throws {
        let (name, look) = named, mono = try LabelFont(directory: LookTests.fonts), window = ScaledWindow(scale: scale)
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            for tabs in [24, 100] {
                let strip = TabStrip(look: look, mono: mono), rightToLeft = direction == .rightToLeft
                strip.userInterfaceLayoutDirection = direction
                strip.frame = NSRect(x: 0, y: 0, width: Double(ShellApp.leastFrame.width) - 86, height: ShellApp.titleRow)
                window.contentView?.addSubview(strip)
                defer { strip.removeFromSuperview() }
                var items = TitleBarAndMarkTests.items(tabs)
                items[tabs - 1].mark = .needsYou
                strip.show(items, selected: TabID(1))
                strip.layoutSubtreeIfNeeded()
                let label = "\(name), \(scale)x, \(rightToLeft ? "right to left" : "left to right"), \(tabs) tabs"
                let (core, grey) = try Self.countInk(strip.count, number: look.textSecondary)
                let dot = try #require(core.first.flatMap { first in core.last.map { first ... $0 } }, "\(label): no dot drawn")
                let number = rightToLeft ? grey.last { $0 < dot.lowerBound } : grey.first { $0 > dot.upperBound }
                let drawn = try #require(number, "\(label): no number drawn after the dot")
                #expect(rightToLeft ? !grey.contains { $0 > dot.upperBound } : !grey.contains { $0 < dot.lowerBound }, "\(label): ink stands before the dot")
                let gap = rightToLeft ? (dot.lowerBound - drawn - 1) / Self.countScale : (drawn - dot.upperBound - 1) / Self.countScale
                let digit = String(rightToLeft ? String(tabs).last! : String(tabs).first!), wanted = 6 + Self.bearing(of: digit, mono.font(Look.Step.micro.points), trailing: rightToLeft)
                #expect(abs(gap - wanted) <= 0.5, "\(label): the dot's core is \(gap) pt from the number's ink, not 6 pt and the digit's \(wanted - 6) pt bearing")
            }
        }
    }

    static let countScale = 4.0

    /// The count drawn offscreen at ``countScale`` pixels a point: the columns that hold the dot's
    /// core (an opaque pixel of the error ink, red over green), and those that hold grey ink (a
    /// pixel nine tenths as opaque as the `number`'s ink or more, its channels even: the number and
    /// the chevron). The dot's halo is neither. The bar is the ink's own: the dark look's number is
    /// 78 % opaque; drawn offscreen by `cacheDisplay` on macOS 26 it reads 95 % (on screen it is
    /// 78 %, as on macOS 15).
    static func countInk(_ count: NSView, number: Tint) throws -> (core: [Double], grey: [Double]) {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(Double(count.bounds.width) * countScale), pixelsHigh: Int(Double(count.bounds.height) * countScale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = count.bounds.size
        count.cacheDisplay(in: count.bounds, to: bitmap)
        var core: [Double] = [], grey: [Double] = []
        for x in 0 ..< bitmap.pixelsWide {
            let pixels = (0 ..< bitmap.pixelsHigh).compactMap { bitmap.colorAt(x: x, y: $0)?.usingColorSpace(.sRGB) }
            if pixels.contains(where: { $0.alphaComponent > 0.9 && $0.redComponent - $0.greenComponent > 0.25 }) { core.append(Double(x)) }
            if pixels.contains(where: { $0.alphaComponent >= 0.9 * number.alpha && abs($0.redComponent - $0.greenComponent) < 0.08 && abs($0.greenComponent - $0.blueComponent) < 0.08 }) { grey.append(Double(x)) }
        }
        return (core, grey)
    }

    /// The room `character` leaves in its advance before its ink in `font`, or after it when
    /// `trailing`.
    static func bearing(of character: String, _ font: CTFont, trailing: Bool) -> Double {
        var glyph = CGGlyph(), character = character.utf16.first!
        CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        let box = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
        let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
        return trailing ? advance - Double(box.maxX) : Double(box.minX)
    }

    /// The least window keeps its squeezed tabs, fade and count: the lane stops at a fading edge and
    /// reaches a foot past one that does not; the fades stop a hairline above the band's foot, so the
    /// card's edge runs under them; the count, with a needs-you dot before its number, and + stand in
    /// the band's middle; a tab dragged and let go is placed by its middle, either way.
    /// The tabs stand 2 pt under the top of whatever row AppKit gives the strip (38 pt on macOS 15,
    /// 40 on macOS 26) down to its foot, + and the count in their middle.
    @Test func theTabsStandTwoPointsUnderAnyRowsTop() throws {
        for row in [38.0, 40.0] {
            let strip = TabStrip(look: .light, mono: try LabelFont(directory: LookTests.fonts))
            strip.frame = NSRect(x: 0, y: 0, width: 600, height: row)
            strip.show(TitleBarAndMarkTests.items(2), selected: TabID(1))
            strip.layoutSubtreeIfNeeded()
            let tab = try #require(strip.tabs.first)
            #expect(abs(Double(tab.frame.height) - (row - 2)) < 0.5 && abs(Double(tab.frame.minY)) < 0.5, "in a \(row) pt row the tab is \(tab.frame)")
            #expect(abs(Double(strip.add.frame.midY) - (2 + (row - 2) / 2)) < 0.5, "in a \(row) pt row + is at \(strip.add.frame.midY), not the tabs' middle")
        }
    }

    @Test func theLeastWindowKeepsItsSqueezedTabsFadeAndCount() throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let strip = TabStrip(look: .light, mono: try LabelFont(directory: LookTests.fonts))
            strip.userInterfaceLayoutDirection = direction
            strip.frame = NSRect(x: 0, y: 0, width: Double(ShellApp.leastFrame.width) - 86, height: ShellApp.titleRow)
            var items = TitleBarAndMarkTests.items(4)
            items[3].mark = .needsYou
            strip.show(items, selected: TabID(1))
            strip.layoutSubtreeIfNeeded()
            let row = strip.row, middle = ShellApp.titleRow - TabStrip.tall(in: ShellApp.titleRow) / 2
            #expect(row.width == TabRow.narrowest && row.scrolls && !strip.count.isHidden && !strip.fades.after.isHidden, "\(direction.rawValue): the least window does not squeeze, fade and count")
            #expect(abs(Double(strip.lane.frame.width) - (row.room + TabButton.foot)) < 0.5, "\(direction.rawValue): the lane is \(strip.lane.frame.width) pt, not the room and the leading foot")
            #expect(abs(Double(strip.fades.after.frame.maxY) - (ShellApp.titleRow - Look.hairline)) < 0.5, "\(direction.rawValue): the fade covers the card's edge")
            #expect(strip.needsYouHidden && strip.count.attributedTitle.containsAttachments && strip.count.attributedTitle.string.hasSuffix("4"), "\(direction.rawValue): the count has no needs-you dot before it")
            #expect(strip.subviews.allSatisfy { !($0 is StateGlyph) }, "\(direction.rawValue): a needs-you dot stands outside the count")
            #expect(abs(Double(strip.count.frame.midY) - middle) < 0.5 && abs(Double(strip.add.frame.midY) - middle) < 0.5, "\(direction.rawValue): the count or + is not in the band's middle")
            let first = strip.tabs[0]
            #expect(abs(Double(first.frame.height) - TabStrip.tall(in: ShellApp.titleRow)) < 0.5 && abs(Double(first.frame.minY)) < 0.5, "\(direction.rawValue): the tab \(first.frame) does not stand on the band's foot")
            strip.frame = NSRect(x: 0, y: 0, width: 1000, height: ShellApp.titleRow)
            strip.layoutSubtreeIfNeeded()
            #expect(!strip.needsYouHidden && !strip.count.attributedTitle.containsAttachments, "\(direction.rawValue): every tab in view, the count still has a dot")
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
