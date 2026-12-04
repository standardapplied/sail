import AppKit
import Foundation
import SailKitTestSupport
@testable import SailControls
import SailLook
@testable import SailShell
import SailVT
import Testing

/// A list's frame cuts what it holds to its corners inside its hairline (the spec
/// `sail-app-chosen-is-lighter-and-a-card-clips-its-rows`): a first or last row's fill follows the
/// frame's inner corner and the hairline is whole round it. Each case is drawn twice by the
/// frame's layers, as the window's server composites them: with nothing lit, then with rows lit;
/// every pixel of the two is then held to where it lies.
@MainActor @Suite struct ChosenCornerTests {
    init() {
        ExitWatch.install()
    }

    static let width = 240.0, margin = 6.0

    /// A view `margin` in from the edges of a ground in the look's canvas, in a window.
    struct Stage {
        let window: NSWindow
        let ground: NSView

        @MainActor init(_ frame: NSView, height: Double, look: Look) {
            ground = NSView()
            ground.wantsLayer = true
            ground.layer?.backgroundColor = NSColor(Tint(look.canvas)).cgColor
            frame.frame = NSRect(x: ChosenCornerTests.margin, y: ChosenCornerTests.margin, width: ChosenCornerTests.width, height: height)
            ground.addSubview(frame)
            window = LookSwitchTests.window(ground, NSSize(width: ChosenCornerTests.width + 2 * ChosenCornerTests.margin, height: height + 2 * ChosenCornerTests.margin))
        }

        /// The ground and what stands on it at `scale` pixels a point, its rows from the top.
        @MainActor func drawn(scale: Double) throws -> Pixels {
            settle()
            let wide = Int(Double(ground.bounds.width) * scale), high = Int(Double(ground.bounds.height) * scale)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: scale, y: scale)
            try #require(ground.layer).render(in: context)
            let bytes = try #require(context.data).bindMemory(to: UInt8.self, capacity: wide * high * 4)
            return Pixels(wide: wide, high: high, scale: scale, bytes: Array(UnsafeBufferPointer(start: bytes, count: wide * high * 4)))
        }

        /// Laid out and drawn as a turn of the run loop leaves it: the layers that owe a drawing
        /// draw when their transaction is committed.
        @MainActor func settle() {
            ground.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }

        /// `rect` of `view` on the ground, measured from the ground's top as ``Pixels`` reads.
        @MainActor func place(_ rect: NSRect, of view: NSView) -> CGRect {
            let on = view.convert(rect, to: ground)
            return CGRect(x: on.minX, y: ground.bounds.height - on.maxY, width: on.width, height: on.height)
        }
    }

    struct Pixels {
        let wide: Int, high: Int
        let scale: Double
        let bytes: [UInt8]

        func at(_ x: Int, _ y: Int) -> [Int] {
            (0 ..< 3).map { Int(bytes[(y * wide + x) * 4 + $0]) }
        }

        func at(point x: Double, _ y: Double) -> [Int] {
            at(Int(x * scale), Int(y * scale))
        }

        /// The corners and the middles of the sides of the pixel `x`, `y`, in points.
        func rim(_ x: Int, _ y: Int) -> [CGPoint] {
            [0.0, 0.5, 1].flatMap { across in [0.0, 0.5, 1].map { down in CGPoint(x: (Double(x) + across) / scale, y: (Double(y) + down) / scale) } }
        }
    }

    /// How far inside `box` with corners of `radius` the point is; negative outside it.
    static func depth(_ point: CGPoint, in box: CGRect, radius: Double) -> Double {
        let x = abs(Double(point.x - box.midX)) - (Double(box.width) / 2 - radius), y = abs(Double(point.y - box.midY)) - (Double(box.height) / 2 - radius)
        return radius - (max(x, 0) * max(x, 0) + max(y, 0) * max(y, 0)).squareRoot() - min(max(x, y), 0)
    }

    /// The frame's hairline as it is drawn, centred on the frame's edge: its outer half on the
    /// ground around the frame, its inner half on the surface, so a pixel of it lies between the two.
    static func hairlines(_ look: Look) -> [[Int]] {
        [look.canvas, look.surface].map { channels($0.blended(toward: look.separator.rgb, by: look.separator.alpha)) }
    }

    static func hairline(_ pixel: [Int], _ look: Look) -> Bool {
        let ends = hairlines(look)
        return (0 ..< 3).allSatisfy { pixel[$0] >= min(ends[0][$0], ends[1][$0]) - 1 && pixel[$0] <= max(ends[0][$0], ends[1][$0]) + 1 }
    }

    static func channels(_ rgb: RGB) -> [Int] {
        [Int(rgb.red), Int(rgb.green), Int(rgb.blue)]
    }

    static func near(_ one: [Int], _ other: [Int], within: Int = 2) -> Bool {
        zip(one, other).allSatisfy { abs($0 - $1) <= within }
    }

    /// How far a pixel the inner corner crosses may lie outside its two colours: the cut's fringe
    /// and the hairline's share that pixel, each antialiased alone, so at most a quarter of the
    /// fill's own step over the surface (7 % of 255 for a chosen row) falls on the hairline's part
    /// of it.
    static let fringe = 4

    /// Holds `lit` (the frame with fills in `tiles`, each a box on the ground and its tint) against
    /// `bare` (the same with none), pixel by pixel. A pixel no part of which is inside the frame's
    /// inner corners (the frame less its hairline, at the panel's corner less the hairline) is the
    /// bare frame's exactly: the ground past the corners, and the hairline whole. A pixel wholly
    /// inside them is its tile's fill on the surface where it is wholly in a tile, and the bare
    /// frame's where it is wholly out of every tile. One the inner corner crosses lies between the
    /// hairline and the fill, within ``fringe``. Returns what it found wrong, and how many pixels the arcs crossed.
    static func faults(lit: Pixels, bare: Pixels, frame: CGRect, tiles: [(box: CGRect, tint: Tint)], look: Look) -> (found: [String], crossed: Int) {
        let inner = frame.insetBy(dx: Look.hairline, dy: Look.hairline), radius = ListFrame.inside
        var found: [String: Int] = [:], first: [String: String] = [:], crossed = 0
        func fault(_ what: String, _ x: Int, _ y: Int, _ drawn: [Int], _ wanted: String) {
            found[what, default: 0] += 1
            if first[what] == nil { first[what] = "first at \(x), \(y): \(drawn), \(wanted)" }
        }
        for y in 0 ..< lit.high {
            for x in 0 ..< lit.wide {
                let rim = lit.rim(x, y), depths = rim.map { depth($0, in: inner, radius: radius) }
                let drawn = lit.at(x, y), was = bare.at(x, y)
                guard let deepest = depths.max(), let shallowest = depths.min() else { continue }
                if deepest <= 1e-6 {
                    if drawn != was { fault("outside the inner corners a pixel changed", x, y, drawn, "was \(was)") }
                    continue
                }
                let within = tiles.filter { tile in rim.contains { tile.box.insetBy(dx: -1e-6, dy: -1e-6).contains($0) } }
                let whole = within.first { tile in rim.allSatisfy { tile.box.insetBy(dx: -1e-6, dy: -1e-6).contains($0) } }
                if shallowest >= -1e-6 {
                    if let whole {
                        let tile = channels(look.surface.blended(toward: whole.tint.rgb, by: whole.tint.alpha))
                        if !near(drawn, tile) || drawn == was { fault("a pixel in a lit row is not its fill", x, y, drawn, "its fill \(tile), bare \(was)") }
                    } else if within.isEmpty, drawn != was {
                        fault("a pixel in no lit row changed", x, y, drawn, "was \(was)")
                    }
                    continue
                }
                guard let whole else { continue }
                crossed += 1
                let ends = [channels(look.surface.blended(toward: whole.tint.rgb, by: whole.tint.alpha))] + hairlines(look)
                let between = (0 ..< 3).allSatisfy { channel in drawn[channel] >= ends.map { $0[channel] }.min()! - fringe && drawn[channel] <= ends.map { $0[channel] }.max()! + fringe }
                if !between { fault("a pixel on the inner corner is neither the hairline nor the fill", x, y, drawn, "the fill and the hairline \(ends), bare \(was)") }
            }
        }
        return (found.sorted { $0.key < $1.key }.map { "\($0.value) times, \($0.key), \(first[$0.key] ?? "")" }, crossed)
    }

    /// The bare frame is a rounded box: the ground at its very corners, its hairline at the middle
    /// of each side, the surface inside. Without this the pixel-by-pixel hold would pass on a frame
    /// that drew nothing.
    static func notAFrame(_ bare: Pixels, frame: CGRect, look: Look) -> [String] {
        let half = 0.5 / bare.scale
        let (left, right, top, bottom) = (Double(frame.minX), Double(frame.maxX), Double(frame.minY), Double(frame.maxY))
        let corners: [(Double, Double)] = [(left + half, top + half), (right - half, top + half), (left + half, bottom - half), (right - half, bottom - half)]
        let sides: [(Double, Double)] = [(Double(frame.midX), top + half), (Double(frame.midX), bottom - half), (left + half, Double(frame.midY)), (right - half, Double(frame.midY))]
        let inside = bare.at(point: Double(frame.midX), bottom - 3)
        return corners.filter { bare.at(point: $0.0, $0.1) != channels(look.canvas) }.map { "the corner at \($0) is \(bare.at(point: $0.0, $0.1)), not the ground" }
            + sides.filter { !hairline(bare.at(point: $0.0, $0.1), look) }.map { "the side at \($0) is \(bare.at(point: $0.0, $0.1)), not the hairline" }
            + (near(inside, channels(look.surface)) ? [] : ["inside it is \(inside), not the surface"])
    }

    static func list(_ ids: [String], head: Bool, look: Look, direction: NSUserInterfaceLayoutDirection) throws -> SailList {
        let list = SailList(rowStyle: .list, look: look, mono: try LabelFont(directory: LookTests.fonts))
        list.userInterfaceLayoutDirection = direction
        list.entries = (head ? [.head("Yours", count: ids.count)] : []) + ids.map { .item(SailList.Item(id: $0, name: $0, voice: $0, content: NSView())) }
        return list
    }

    static func height(_ list: SailList) -> Double {
        list.entries.indices.reduce(0.0) { $0 + Double(list.tableView(list, heightOfRow: $1)) }
    }

    /// The part of the row of `id` its fill covers (all but its hairline), on the ground.
    static func tile(_ id: String, in list: SailList, on stage: Stage) throws -> CGRect {
        let index = try #require(list.entries.indices.first { list.item(at: $0)?.id == id })
        let row = try #require(list.rowView(atRow: index, makeIfNecessary: true) as? SailRowView)
        return stage.place(NSRect(x: 0, y: Look.hairline, width: Double(row.bounds.width), height: Double(row.bounds.height) - Look.hairline), of: row)
    }

    static func hover(_ id: String, _ hovered: Bool, in list: SailList) throws {
        let index = try #require(list.entries.indices.first { list.item(at: $0)?.id == id })
        try #require(list.rowView(atRow: index, makeIfNecessary: true) as? SailRowView).hovered = hovered
    }

    nonisolated static let cases: [(String, Look, NSUserInterfaceLayoutDirection)] = [
        ("light", .light, .leftToRight), ("dark", .dark, .leftToRight), ("light right to left", .light, .rightToLeft), ("dark right to left", .dark, .rightToLeft),
    ]

    /// The owner's screenshot of 3 Dec: one row under the head, chosen. Its fill ends at the
    /// frame's two bottom corners and the hairline is whole round them, at 1x and 2x.
    @Test(arguments: cases)
    func oneChosenRowFollowsTheFramesBottomCorners(_ name: String, _ look: Look, _ direction: NSUserInterfaceLayoutDirection) throws {
        let list = try Self.list(["test"], head: true, look: look, direction: direction)
        let frame = ListFrame(scrolling: list, look: look)
        frame.height = Self.height(list)
        let stage = Stage(frame, height: Self.height(list) + 2 * Look.hairline, look: look)
        defer { stage.window.orderOut(nil) }
        for scale in [1.0, 2.0] {
            list.select(nil)
            let bare = try stage.drawn(scale: scale)
            #expect(Self.notAFrame(bare, frame: stage.place(frame.bounds, of: frame), look: look) == [], "\(name) at \(scale)x: the bare frame is not a rounded box in its hairline")
            list.select("test")
            let tile = try Self.tile("test", in: list, on: stage)
            #expect(Double(tile.maxY) == Double(stage.place(frame.bounds, of: frame).maxY) - Look.hairline, "\(name): the row \(tile) does not end at the frame's hairline")
            let held = Self.faults(lit: try stage.drawn(scale: scale), bare: bare, frame: stage.place(frame.bounds, of: frame), tiles: [(tile, look.fillChosen)], look: look)
            #expect(held.found.isEmpty && held.crossed >= 8, "\(name) at \(scale)x: \(held.found), \(held.crossed) pixels on the corners")
        }
    }

    /// The last of three rows under the pointer, and the first of a list with no head chosen: the
    /// hover fill follows the bottom corners and the chosen one the top corners.
    @Test(arguments: cases)
    func aFirstAndALastRowFollowAllFourCorners(_ name: String, _ look: Look, _ direction: NSUserInterfaceLayoutDirection) throws {
        let list = try Self.list(["one", "two", "three"], head: false, look: look, direction: direction)
        let frame = ListFrame(scrolling: list, look: look)
        frame.height = Self.height(list)
        let stage = Stage(frame, height: Self.height(list) + 2 * Look.hairline, look: look)
        defer { stage.window.orderOut(nil) }
        for scale in [1.0, 2.0] {
            list.select(nil)
            try Self.hover("three", false, in: list)
            let bare = try stage.drawn(scale: scale)
            list.select("one")
            try Self.hover("three", true, in: list)
            let tiles = [(try Self.tile("one", in: list, on: stage), look.fillChosen), (try Self.tile("three", in: list, on: stage), look.fillHover)]
            let held = Self.faults(lit: try stage.drawn(scale: scale), bare: bare, frame: stage.place(frame.bounds, of: frame), tiles: tiles, look: look)
            #expect(held.found.isEmpty && held.crossed >= 16, "\(name) at \(scale)x: \(held.found), \(held.crossed) pixels on the corners")
        }
    }

    /// Rows that scroll are cut as they pass: a frame shorter than its rows, scrolled so a chosen
    /// row is cut by its top and a hovered one by its bottom.
    @Test(arguments: cases)
    func rowsThatScrollAreCutAsTheyPass(_ name: String, _ look: Look, _ direction: NSUserInterfaceLayoutDirection) throws {
        let list = try Self.list((1 ... 8).map { "row \($0)" }, head: false, look: look, direction: direction)
        let frame = ListFrame(scrolling: list, look: look)
        frame.height = Self.height(list)
        let row = Double(list.tableView(list, heightOfRow: 0)), shown = 2 * row + 26
        let stage = Stage(frame, height: shown + 2 * Look.hairline, look: look)
        defer { stage.window.orderOut(nil) }
        let scroll = try #require(frame.scroll)
        scroll.scroller.alphaValue = 0
        stage.ground.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 2 * row + 4))
        scroll.reflectScrolledClipView(scroll.contentView)
        for scale in [1.0, 2.0] {
            list.select(nil)
            try Self.hover("row 5", false, in: list)
            let bare = try stage.drawn(scale: scale)
            list.select("row 3")
            try Self.hover("row 5", true, in: list)
            let tiles = [(try Self.tile("row 3", in: list, on: stage), look.fillChosen), (try Self.tile("row 5", in: list, on: stage), look.fillHover)]
            let box = stage.place(frame.bounds, of: frame)
            #expect(tiles[0].0.minY < box.minY && tiles[1].0.maxY > box.maxY, "\(name): the rows \(tiles.map(\.0)) do not run past the frame \(box)")
            let held = Self.faults(lit: try stage.drawn(scale: scale), bare: bare, frame: box, tiles: tiles, look: look)
            #expect(held.found.isEmpty && held.crossed >= 16, "\(name) at \(scale)x: \(held.found), \(held.crossed) pixels on the corners")
        }
    }

    /// The frame cuts by its scroller's layer alone: the frame's corner less its hairline, set once.
    @Test func theScrollerIsCutToTheFramesInnerCorner() throws {
        let frame = ListFrame(scrolling: NSView(), look: .light), layer = try #require(frame.scroll?.layer)
        #expect(Double(layer.cornerRadius) == Look.Corner.panel - Look.hairline && layer.masksToBounds && frame.layer?.masksToBounds != true)
    }
}

/// Rows chosen together read as one block (the same spec, 3): the first rounds its top corners,
/// the last its bottom, those between none, so no pixel of the ground shows where two meet; a
/// chosen row alone, or one beside a row under the pointer, keeps its four.
@MainActor @Suite struct ChosenBlockTests {
    init() {
        ExitWatch.install()
    }

    @MainActor struct Tree {
        let list: SailList
        let stage: ChosenCornerTests.Stage
        let look: Look

        @MainActor init(look: Look, direction: NSUserInterfaceLayoutDirection) throws {
            self.look = look
            list = SailList(rowStyle: .tree, look: look, mono: try LabelFont(directory: LookTests.fonts))
            list.userInterfaceLayoutDirection = direction
            list.allowsMultipleSelection = true
            list.entries = (1 ... 6).map { .item(SailList.Item(id: "\($0)", name: "\($0)", voice: "\($0)", content: NSView())) }
            stage = ChosenCornerTests.Stage(list, height: ChosenCornerTests.height(list), look: look)
        }

        @MainActor func row(_ index: Int) throws -> SailRowView {
            try #require(list.rowView(atRow: index, makeIfNecessary: true) as? SailRowView)
        }

        /// The tile of the row at `index`, on the ground.
        @MainActor func tile(_ index: Int) throws -> CGRect {
            let row = try row(index)
            return stage.place(row.bounds.insetBy(dx: RowStyle.tree.margin, dy: 0), of: row)
        }

        @MainActor func choose(_ rows: [Int]) {
            list.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
        }

        var ground: [Int] {
            ChosenCornerTests.channels(look.canvas)
        }

        func on(_ tint: Tint) -> [Int] {
            ChosenCornerTests.channels(look.canvas.blended(toward: tint.rgb, by: tint.alpha))
        }

        /// The four corner pixels of the row's tile: its top two, then its bottom two.
        @MainActor func corners(_ index: Int, in drawn: ChosenCornerTests.Pixels) throws -> (top: [[Int]], bottom: [[Int]]) {
            let tile = try tile(index), half = 0.5 / drawn.scale
            let xs = [Double(tile.minX) + half, Double(tile.maxX) - half]
            return (xs.map { drawn.at(point: $0, Double(tile.minY) + half) }, xs.map { drawn.at(point: $0, Double(tile.maxY) - half) })
        }
    }

    @Test(arguments: ChosenCornerTests.cases)
    func rowsChosenTogetherAreOneBlock(_ name: String, _ look: Look, _ direction: NSUserInterfaceLayoutDirection) throws {
        let tree = try Tree(look: look, direction: direction)
        defer { tree.stage.window.orderOut(nil) }
        let chosen = tree.on(look.fillChosen), hover = tree.on(look.fillHover)
        try #require(RowStyle.tree.radius > 0 && chosen != tree.ground && hover != chosen)
        for scale in [1.0, 2.0] {
            tree.choose([1, 2, 3, 5])
            try tree.row(4).hovered = true
            let drawn = try tree.stage.drawn(scale: scale)
            let first = try tree.corners(1, in: drawn), between = try tree.corners(2, in: drawn), last = try tree.corners(3, in: drawn)
            #expect(first.top.allSatisfy { $0 == tree.ground } && last.bottom.allSatisfy { $0 == tree.ground }, "\(name) at \(scale)x: the block's own corners are \(first.top) and \(last.bottom), not round")
            let joins = first.bottom + between.top + between.bottom + last.top
            #expect(joins.allSatisfy { ChosenCornerTests.near($0, chosen) }, "\(name) at \(scale)x: where chosen rows meet the corners are \(joins), the tile is \(chosen): a notch")
            let pointed = try tree.corners(4, in: drawn), alone = try tree.corners(5, in: drawn)
            #expect((pointed.top + pointed.bottom + alone.top + alone.bottom).allSatisfy { $0 == tree.ground }, "\(name) at \(scale)x: a row under the pointer \(pointed) or chosen alone beside it \(alone) lost a corner")
            let middle = try tree.tile(4)
            #expect(ChosenCornerTests.near(drawn.at(point: Double(middle.midX), Double(middle.midY)), hover), "\(name) at \(scale)x: the row under the pointer is not on the hover fill")
            try tree.row(4).hovered = false
        }
    }

    /// As the choice changes, only the rows whose state or corners change are drawn again.
    @Test func aChangedChoiceRedrawsOnlyTheRowsItChanges() throws {
        let tree = try Tree(look: .light, direction: .leftToRight)
        defer { tree.stage.window.orderOut(nil) }
        tree.choose([0, 1, 2, 3])
        tree.stage.settle()
        let rows = try (0 ... 5).map { try tree.row($0) }
        tree.stage.settle()
        let before = rows.map(\.draws)
        tree.choose([0, 1, 2, 3])
        tree.stage.settle()
        try #require(rows.map(\.draws) == before, "the same choice made again drew rows: \(rows.map(\.draws)) after \(before)")
        tree.choose([0, 1, 2])
        let owing = rows.indices.filter { rows[$0].layer?.needsDisplay() == true || rows[$0].needsDisplay }
        tree.stage.settle()
        let again = rows.indices.filter { rows[$0].draws != before[$0] }
        #expect(again == [2, 3], "letting the last of four go drew rows \(again) again, \(owing) owing a drawing")
        let drawn = try tree.stage.drawn(scale: 2)
        let last = try tree.corners(2, in: drawn), letGo = try tree.corners(3, in: drawn)
        #expect(last.bottom.allSatisfy { $0 == tree.ground } && last.top.allSatisfy { ChosenCornerTests.near($0, tree.on(Look.light.fillChosen)) } && letGo.top.allSatisfy { $0 == tree.ground })
        tree.stage.settle()
        let then = rows.map(\.draws)
        tree.choose([1, 2])
        tree.stage.settle()
        let after = rows.indices.filter { rows[$0].draws != then[$0] }
        #expect(after == [0, 1], "letting the first of three go drew rows \(after) again")
        let first = try tree.corners(1, in: try tree.stage.drawn(scale: 2))
        #expect(first.top.allSatisfy { $0 == tree.ground } && first.bottom.allSatisfy { ChosenCornerTests.near($0, tree.on(Look.light.fillChosen)) })
    }
}
