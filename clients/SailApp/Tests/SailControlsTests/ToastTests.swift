import AppKit
@testable import SailControls
import SailLook
import Testing

/// A toast and the stack of them: what each state shows and where, mirrored right to left; the box
/// and the progress line as drawn at 1x and 2x in both looks; the stack's order, cap and count; a
/// result's time by a clock stepped by hand, held by the pointer; its motion and none of it while
/// motion is reduced; what a click reaches. Every stack here has a motion setting and a clock of
/// its own: nothing is shared with another suite.
@MainActor @Suite struct ToastTests {
    static let working = Toast.Says(.working(0.5), words: "Downloading 3 of 12 from harbor", detail: "41 MB of 120 MB", action: "Stop")
    static let done = Toast.Says(.done, words: "Downloaded my-pic.png", detail: "to Downloads", action: "Show in Finder")
    static let failed = Toast.Says(.failed, words: "Lost harbor for 2 minutes.", detail: "1 of 3 downloaded.", action: "Try again")

    /// The waits a stack asked for, run as the time is passed by hand.
    @MainActor final class Waits {
        private var now = 0.0, asked = 0
        private var waiting: [(id: Int, due: Double, wake: @MainActor () -> Void)] = []

        var count: Int {
            waiting.count
        }

        var clock: ToastClock {
            ToastClock { [self] seconds, wake in
                asked += 1
                let id = asked
                waiting.append((id, now + seconds, wake))
                return { [self] in waiting.removeAll { $0.id == id } }
            }
        }

        func pass(_ seconds: Double) {
            now += seconds
            let due = waiting.filter { $0.due <= now }
            waiting.removeAll { $0.due <= now }
            for wait in due {
                wait.wake()
            }
        }
    }

    /// A stack 800 by 500 pt and what it told, by id.
    @MainActor final class Stage {
        let waits: Waits
        let stack: ToastStack
        var told: [String] = []

        init(reduced: Bool = true, look: Look = .light, size: NSSize = NSSize(width: 800, height: 500), rightToLeft: Bool = false) {
            let waits = Waits()
            self.waits = waits
            stack = ToastStack(look: look, motion: Motion(reduced: reduced), clock: waits.clock)
            stack.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
            stack.frame = NSRect(origin: .zero, size: size)
            stack.onAction = { [unowned self] in self.told.append("action \($0)") }
            stack.onClose = { [unowned self] in self.told.append("close \($0)") }
            stack.onLeft = { [unowned self] in self.told.append("left \($0)") }
        }

        func show(_ says: [Toast.Says], from first: Int = 1) {
            stack.show(says.enumerated().map { ToastStack.Item(id: first + $0.offset, says: $0.element) })
            stack.layoutSubtreeIfNeeded()
        }
    }

    static func toast(_ says: Toast.Says, look: Look = .light, rightToLeft: Bool = false) -> Toast {
        let toast = Toast(says, look: look)
        toast.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
        toast.frame = NSRect(x: 0, y: 0, width: ToastMeasure.width, height: toast.height(at: ToastMeasure.width))
        toast.layoutSubtreeIfNeeded()
        toast.progress?.layout()
        return toast
    }

    /// `control`'s box in its toast, from the toast's leading bottom corner.
    static func box(_ control: NSView, in toast: Toast) -> NSRect {
        toast.convert(control.alignmentRect(forFrame: control.frame), from: control.superview)
    }

    static func ink(_ line: NSAttributedString) -> NSColor? {
        line.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    // MARK: One toast

    @Test func itsStateSaysWhatItShows() throws {
        let toast = Self.toast(Self.working)
        #expect(near(toast.frame.height, 60), "two lines stand \(toast.frame.height) pt tall")
        #expect(toast.said.map(\.string) == ["Downloading 3 of 12 from harbor", "41 MB of 120 MB"])
        #expect(toast.said.map { $0.attribute(.font, at: 0, effectiveRange: nil) as? NSFont } == [NSFont.interface(.label), NSFont.interface(.small)])
        #expect(toast.said.map(Self.ink) == [NSColor(Look.light.turnedOver.text), NSColor(Look.light.turnedOver.textTertiary)])
        #expect(!toast.action.isHidden && toast.action.title == "Stop" && toast.close.isHidden, "work under way is stopped, not closed")
        let line = try #require(toast.progress)
        #expect(near(toast.convert(line.frame, from: line.superview), NSRect(x: 1, y: 1, width: 338, height: 2)), "the line stands at \(line.frame), not inside the hairline along the foot")
        #expect(abs(Double(line.bar.bounds.width) - 169) < 0.5 && line.bar.animation(forKey: "grow") == nil, "the line stands at \(line.bar.bounds.width) of 338")
        let stop = Self.box(toast.action, in: toast)
        #expect(near(stop.maxX, 327) && near(stop.midY, 30) && near(stop.height, 28), "Stop stands at \(stop)")
        toast.say(Toast.Says(.working(0.75), words: "Downloading 9 of 12 from harbor", detail: "90 MB of 120 MB", action: "Stop"))
        #expect(toast.progress === line && abs(Double(line.bar.bounds.width) - 253.5) < 0.5, "the line was made again, or stands at \(line.bar.bounds.width)")
        toast.say(Self.done)
        toast.layoutSubtreeIfNeeded()
        #expect(toast.progress == nil && line.superview == nil && toast.action.title == "Show in Finder" && !toast.close.isHidden)
        let close = Self.box(toast.close, in: toast), show = Self.box(toast.action, in: toast)
        #expect(near(close.maxX, 327) && near(close.width, 20) && near(close.midY, 30) && near(show.maxX, close.minX - 10), "\(show) \(close)")
        #expect(toast.said.map(Self.ink) == [NSColor(Look.light.turnedOver.text), NSColor(Look.light.turnedOver.textTertiary)])
        toast.say(Self.failed)
        #expect(toast.said.map(Self.ink) == [NSColor(Tint(Look.light.turnedOver.error)), NSColor(Look.light.turnedOver.textTertiary)], "a failure's first line alone is in the error ink")
        #expect(toast.action.title == "Try again" && !toast.close.isHidden && toast.progress == nil)
        toast.say(Toast.Says(.done, words: "Deleted 12 items"))
        #expect(toast.said.count == 1 && toast.action.isHidden && !toast.close.isHidden && near(CGFloat(toast.height(at: ToastMeasure.width)), 42), "one line and a close stand \(toast.height(at: ToastMeasure.width)) pt tall")
        toast.say(Toast.Says(.working(nil), words: "Deleting 12 items"))
        #expect(toast.progress?.fraction == .some(nil) && toast.close.isHidden && near(CGFloat(toast.height(at: ToastMeasure.width)), 42))
    }

    static func lines(_ toast: Toast) -> ToastLines? {
        toast.subviews.flatMap(all).compactMap { $0 as? ToastLines }.first
    }

    /// The longest sentences the app says in a toast today: a drop's, a download's, a paste's.
    static let sentences = [
        "notes.txt is in iCloud but not on this Mac yet, so nothing was added; download it, then drop again.",
        "Two of the dropped items are named report.txt, and a folder holds one item of a name, so nothing was added.",
        "tide.bin changed while it was downloading, so it was not downloaded.",
        "At most 256 MB are uploaded at once; this is 257 MB.",
    ]

    @Test func aSentenceWrapsOntoTwoRowsAndTheToastGrowsToHoldIt() throws {
        let long = Toast.Says(.failed, words: "The workspace's disk has no room for this drop.", detail: "Nothing was uploaded.", action: "Try again")
        let toast = Self.toast(long), lines = try #require(Self.lines(toast))
        let words = toast.convert(lines.frame, from: lines.superview), again = Self.box(toast.action, in: toast), close = Self.box(toast.close, in: toast)
        #expect(near(toast.frame.height, 80) && near(words.height, 58), "its first line on two rows it stands \(toast.frame.height) pt tall, its words \(words.height)")
        #expect(near(words.minX, 13) && near(words.maxX, again.minX - 10) && near(words.midY, 40) && near(again.midY, 40) && near(close.midY, 40), "the words \(words), Try Again \(again) and × \(close) are not centred on the box")
        #expect(lines.drawn.map(\.string) == [long.words, "Nothing was uploaded."], "a sentence that stands in two rows was cut: \(lines.drawn.map(\.string))")
        let style = toast.said[0].attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.lineBreakMode == .byWordWrapping && style?.maximumLineHeight == 20 && style?.minimumLineHeight == 20)
        toast.say(Toast.Says(.failed, words: "No room.", detail: "The workspace has no room for it, so nothing was uploaded.", action: "Try again"))
        #expect(near(CGFloat(toast.height(at: ToastMeasure.width)), 78), "a reason on two rows stands \(toast.height(at: ToastMeasure.width)) pt tall")
    }

    /// At a toast's own width every sentence the app says stands whole beside Try Again and a
    /// close; in a narrower tab one past its rows is cut at a word.
    @Test(arguments: [ToastMeasure.width, 268.0]) func aSentenceStandsWholeAtAToastsWidthAndPastItsRowsIsCutAtAWord(width: Double) throws {
        for sentence in Self.sentences {
            let toast = Toast(Toast.Says(.failed, words: sentence, action: "Try again"), look: .light)
            toast.frame = NSRect(x: 0, y: 0, width: width, height: toast.height(at: width))
            toast.layoutSubtreeIfNeeded()
            let lines = try #require(Self.lines(toast)), room = Double(lines.frame.width), drawn = try #require(lines.drawn.first)
            #expect(ToastLines.rows(drawn, at: room) <= ToastMeasure.rows && Double(lines.frame.height) == ToastMeasure.words.lineHeight * Double(ToastLines.rows(drawn, at: room)), "\(drawn.string) stands on \(ToastLines.rows(drawn, at: room)) rows in \(lines.frame)")
            #expect(width < ToastMeasure.width || drawn.string == sentence, "at a toast's width “\(sentence)” is cut: “\(drawn.string)”")
            guard drawn.string != sentence else { continue }
            let kept = drawn.string.dropLast()
            #expect(drawn.string.hasSuffix("…") && sentence.hasPrefix(kept) && sentence.dropFirst(kept.count).first == " ", "“\(drawn.string)” is not \(sentence) cut at a word")
            let more = NSAttributedString(string: sentence.prefix(kept.count + 1) + String(sentence.dropFirst(kept.count + 1).prefix { $0 != " " }) + "…", attributes: drawn.attributes(at: 0, effectiveRange: nil))
            #expect(ToastLines.rows(more, at: room) > ToastMeasure.rows, "one more word would have stood in its rows: \(more.string)")
        }
        let cut = Toast(Toast.Says(.failed, words: Self.sentences[0], action: "Try again"), look: .light)
        cut.frame = NSRect(x: 0, y: 0, width: 268, height: cut.height(at: 268))
        cut.layoutSubtreeIfNeeded()
        #expect(Self.lines(cut)?.drawn.first?.string.hasSuffix("…") == true, "no sentence here is longer than its rows, so the cut was not tried")
    }

    static func all(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(all)
    }

    @Test func rightToLeftItIsMirrored() throws {
        let toast = Self.toast(Self.failed, rightToLeft: true)
        let close = Self.box(toast.close, in: toast), again = Self.box(toast.action, in: toast)
        #expect(near(close.minX, 13) && near(again.minX, close.maxX + 10), "\(again) \(close)")
        let lines = try #require(toast.subviews.flatMap(Self.all).first { $0 is ToastLines })
        #expect(near(toast.convert(lines.frame, from: lines.superview).maxX, 327) && near(toast.convert(lines.frame, from: lines.superview).minX, again.maxX + 10))
        let style = toast.said[0].attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(toast.said.allSatisfy { ($0.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.baseWritingDirection == .natural }, "its words are forced to read right to left, which turns a left to right sentence about")
        #expect(style?.alignment == .right && toast.said.map(\.string) == ["Lost harbor for 2 minutes.", "1 of 3 downloaded."])
        let working = Self.toast(Self.working, rightToLeft: true), line = try #require(working.progress)
        #expect(near(line.bar.frame.maxX, 338) && near(line.bar.frame.width, 169), "the line grows from \(line.bar.frame), not from where reading starts")
        working.userInterfaceLayoutDirection = .leftToRight
        working.layoutSubtreeIfNeeded()
        #expect(near(line.bar.frame.minX, 0) && near(Self.box(working.action, in: working).maxX, 327), "told to read the other way it stayed mirrored")
    }

    @Test func itsButtonsSayWhichWasPressed() {
        let toast = Self.toast(Self.failed)
        var pressed: [String] = []
        toast.onAction = { pressed.append("action") }
        toast.onClose = { pressed.append("close") }
        ControlsTests.press(toast.action)
        ControlsTests.press(toast.close)
        #expect(pressed == ["action", "close"])
    }

    @Test func aNewLookIsTakenWhereItStands() throws {
        let toast = Self.toast(Self.working), line = try #require(toast.progress), frame = toast.frame
        toast.look = .dark
        #expect(toast.box.ground.fill == NSColor(Tint(Look.dark.inverse)).cgColor && toast.box.ground.edge == NSColor(Tint(Look.dark.inverse)).cgColor)
        let over = Look.dark.turnedOver
        #expect(toast.said.map(Self.ink) == [NSColor(over.text), NSColor(over.textTertiary)] && toast.action.look == over && toast.close.look == over)
        #expect(toast.progress === line && line.ink == SpinnerInk.working(over).arc && abs(Double(line.bar.bounds.width) - 169) < 0.5, "the line kept the old look, or lost its share")
        #expect(toast.frame == frame && toast.says == Self.working)
    }

    /// The box is the floating box a picker has turned over to ink: the inverse ground, no line of its own, a panel's corner and
    /// the floating shadow.
    @Test func itIsTheFloatingBox() {
        let toast = Self.toast(Self.done), ground = toast.box.ground, cast = toast.box.cast
        #expect(ground.fill == NSColor(Tint(Look.light.inverse)).cgColor && ground.edge == NSColor(Tint(Look.light.inverse)).cgColor && ground.corner == Look.Corner.panel)
        #expect(cast.depth == .floating && cast.radius == Look.Corner.panel && near(cast.frame, toast.bounds), "the shadow \(cast) is not the floating one around the box")
        #expect(near(toast.box.frame, toast.bounds) && toast.layer?.masksToBounds != true, "the shadow is cut at the toast's own frame")
    }

    // MARK: As drawn

    /// The toast on a ground of the look's error colour, which no shadow darkens into a colour of the
    /// toast's own, drawn at `scale`, read in points from the toast's
    /// top left.
    @MainActor struct Drawn {
        static let margin = 20.0
        let bytes: [UInt8]
        let wide: Int
        let scale: Double

        init(_ toast: Toast, look: Look, scale: Double) throws {
            let size = NSSize(width: Double(toast.frame.width) + 2 * Self.margin, height: Double(toast.frame.height) + 2 * Self.margin)
            let ground = NSView(frame: NSRect(origin: .zero, size: size))
            ground.wantsLayer = true
            ground.layer?.backgroundColor = NSColor(Tint(look.error)).cgColor
            toast.setFrameOrigin(NSPoint(x: Self.margin, y: Self.margin))
            ground.addSubview(toast)
            let window = TestWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = ground
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            ground.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            let wide = Int(Double(size.width) * scale), high = Int(Double(size.height) * scale)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: scale, y: scale)
            try #require(ground.layer).render(in: context)
            let data = try #require(context.data).bindMemory(to: UInt8.self, capacity: wide * high * 4)
            bytes = Array(UnsafeBufferPointer(start: data, count: wide * high * 4))
            self.wide = wide
            self.scale = scale
        }

        func at(_ x: Double, _ y: Double) -> [Double] {
            let index = (Int((y + Self.margin) * scale) * wide + Int((x + Self.margin) * scale)) * 4
            return (0 ..< 3).map { Double(bytes[index + $0]) }
        }
    }

    static func channels(_ tint: Tint) -> [Double] {
        [Double(tint.rgb.red), Double(tint.rgb.green), Double(tint.rgb.blue)]
    }

    /// Turned over to ink, its hairline the same ink, its corners a panel's and the ground showing past
    /// them; the progress line in the inverse's ink, 2 pt along the foot inside the hairline from the
    /// leading edge to the share done, nothing of it under the hairline where the corner turns (a pixel the hairline's inner edge crosses is both).
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theBoxAndTheProgressLineAreDrawn(_ named: (String, Look), _ scale: Double) throws {
        let (name, look) = named, toast = Self.toast(Self.working, look: look), tall = Double(toast.frame.height), half = 0.5 / scale
        let drawn = try Drawn(toast, look: look, scale: scale), said = "\(name) at \(scale)x"
        let pop = Self.channels(Tint(look.inverse)), edge = pop
        let accent = Self.channels(Tint(look.onInverse)), under = accent
        try #require(!pop.near(accent))
        #expect(drawn.at(170, 5).near(pop), "\(said): the box is \(drawn.at(170, 5)), not turned over to ink \(pop)")
        for (side, x, y) in [("top", 170.0, half), ("foot", 170.0, tall - half), ("leading", half, tall / 2), ("trailing", ToastMeasure.width - half, tall / 2)] {
            #expect(drawn.at(x, y).near(edge), "\(said): the \(side) edge is \(drawn.at(x, y)), not its hairline \(edge)")
        }
        for (corner, x, y) in [("top leading", 1.0, 1.0), ("top trailing", ToastMeasure.width - 1, 1.0), ("foot leading", 1.0, tall - 1), ("foot trailing", ToastMeasure.width - 1, tall - 1)] {
            let found = drawn.at(x - half, y - half)
            #expect(!found.near(pop) && !found.near(edge) && !found.near(accent), "\(said): the \(corner) corner is square: \(found) a point in")
        }
        #expect(drawn.at(5, 5).near(pop) && drawn.at(ToastMeasure.width - 5, tall - 5).near(pop), "\(said): the corner is rounder than a panel's")
        for y in [tall - 3 + half, tall - 1 - half] {
            #expect(drawn.at(60, y).near(accent) && drawn.at(169 - half, y).near(accent), "\(said): the line is \(drawn.at(60, y)) \(y) pt down, not the inverse's ink \(accent)")
            #expect(drawn.at(170 + 1, y).near(pop) && drawn.at(300, y).near(pop), "\(said): the line runs past the share done: \(drawn.at(171, y))")
        }
        #expect(drawn.at(60, tall - 3 - half).near(pop), "\(said): the line is taller than 2 pt: \(drawn.at(60, tall - 3 - half))")
        #expect(drawn.at(60, tall - half).near(edge), "\(said): the line lies on the hairline, not inside it: \(drawn.at(60, tall - half))")
        let corner = Look.Corner.panel, inner = corner - Look.hairline + 1 / scale
        var band = 0
        for x in stride(from: half, to: corner, by: 1 / scale) {
            for y in stride(from: tall - 3 + half, to: tall - 1, by: 1 / scale) {
                let out = ((corner - x) * (corner - x) + (y - tall + corner) * (y - tall + corner)).squareRoot()
                guard out > inner, out < corner else { continue }
                band += 1
                #expect(!drawn.at(x, y).near(under), "\(said): the line shows under the hairline at \(x), \(y)")
            }
        }
        try #require(scale < 2 || band > 0, "\(said): no pixel of the line's rows lies wholly in the hairline where the corner turns")
    }

    // MARK: The stack

    @Test func theNewestStandsAtTheCornerAndTheOlderAboveIt() {
        let stage = Stage()
        #expect(stage.stack.toasts.isEmpty)
        stage.show([Self.failed, Self.working])
        let toasts = stage.stack.toasts
        #expect(toasts.map(\.says) == [Self.failed, Self.working])
        #expect(near(toasts[1].frame, NSRect(x: 444, y: 16, width: 340, height: 60)), "the newest stands at \(toasts[1].frame), not 16 pt in from the corner")
        #expect(near(toasts[0].frame, NSRect(x: 444, y: 84, width: 340, height: 60)), "the older stands at \(toasts[0].frame), not 8 pt above it")
        stage.stack.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        stage.stack.layoutSubtreeIfNeeded()
        #expect(near(toasts[1].frame, NSRect(x: 16, y: 16, width: 268, height: 80)) && near(toasts[0].frame.minY, 104), "in a narrow place, its words on two rows, it stands at \(toasts[1].frame), the older at \(toasts[0].frame)")
    }

    @Test func rightToLeftItStandsAtTheOtherCorner() {
        let stage = Stage(rightToLeft: true)
        stage.show([Self.failed, Self.working])
        let toasts = stage.stack.toasts
        #expect(near(toasts[1].frame, NSRect(x: 16, y: 16, width: 340, height: 60)) && near(toasts[0].frame.minX, 16) && near(toasts[0].frame.minY, 84))
        #expect(toasts.allSatisfy { $0.userInterfaceLayoutDirection == .rightToLeft })
        #expect(near(Self.box(toasts[1].action, in: toasts[1]).minX, 13), "its toasts read left to right")
    }

    @Test func pastThreeTheOldestShownCountsTheRest() {
        let stage = Stage(), five = [Self.done, Self.failed, Toast.Says(.failed, words: "No room."), Self.working, Self.working]
        stage.show(five)
        #expect(stage.stack.toasts.map(\.says.words) == ["No room.", Self.working.words, Self.working.words])
        let oldest = stage.stack.toasts[0], alone = oldest.frame.height
        #expect(stage.stack.toasts.map(\.says.detail) == [nil, "41 MB of 120 MB", "41 MB of 120 MB"] && stage.stack.toasts.map(\.counted) == ["and 2 more", nil, nil])
        #expect(oldest.said.map(\.string) == ["No room.", "and 2 more"] && Self.ink(oldest.said[1]) == NSColor(Look.light.turnedOver.textTertiary) && oldest.said[1].attribute(.font, at: 0, effectiveRange: nil) as? NSFont == NSFont.interface(.small))
        #expect(stage.waits.count == 0, "a result that is not shown waits its time")
        stage.show(Array(five.prefix(4)))
        let failed = stage.stack.toasts[0]
        #expect(stage.stack.toasts.map(\.counted) == ["and 1 more", nil, nil] && oldest.said.map(\.string) == ["No room."] && oldest.frame.height < alone, "the count stayed in a toast that is no longer the oldest shown")
        #expect(failed.said.map(\.string) == ["Lost harbor for 2 minutes.", "1 of 3 downloaded.", "and 1 more"] && near(failed.frame.height, 78), "a failure's own second line was lost to the count: \(failed.said.map(\.string)), \(failed.frame.height) pt")
        #expect(near(failed.frame.minY, oldest.frame.maxY + 8), "a toast grown by its count stands \(failed.frame.minY - oldest.frame.maxY) pt over the next")
        stage.show(Array(five.prefix(3)))
        #expect(stage.stack.toasts.map(\.says.detail) == ["to Downloads", "1 of 3 downloaded.", nil] && stage.stack.toasts.allSatisfy { $0.counted == nil })
        #expect(stage.waits.count == 1, "a result waits its time from when it shows")
    }

    @Test func anItemSaysMoreInTheToastItHas() {
        let stage = Stage()
        stage.show([Self.working])
        let toast = stage.stack.toasts[0]
        stage.show([Self.done])
        #expect(stage.stack.toasts == [toast] && toast.says == Self.done && toast.superview === stage.stack)
        stage.show([Self.done], from: 2)
        stage.stack.settle()
        #expect(stage.stack.toasts.map(\.says) == [Self.done] && stage.stack.toasts != [toast] && toast.superview == nil, "another piece of work speaks in the last one's toast")
    }

    @Test func aNewLookReachesEveryToast() {
        let stage = Stage()
        stage.show([Self.failed, Self.working])
        let frames = stage.stack.toasts.map(\.frame)
        stage.stack.look = .dark
        #expect(stage.stack.toasts.allSatisfy { $0.look == .dark } && stage.stack.toasts.map(\.frame) == frames)
        stage.show([Self.failed, Self.working, Self.done])
        #expect(stage.stack.toasts[2].look == .dark)
    }

    // MARK: Time

    @Test func aResultLeavesAfterItsTimeAndNothingElseDoes() {
        let stage = Stage()
        stage.show([Self.failed, Self.working])
        #expect(stage.waits.count == 0, "a failure or work under way waits to leave")
        stage.waits.pass(60)
        #expect(stage.told.isEmpty)
        stage.show([Self.failed, Self.done])
        #expect(stage.waits.count == 1)
        stage.waits.pass(Look.Timing.toastStays - 1)
        #expect(stage.told.isEmpty, "the result left before its time: \(stage.told)")
        stage.show([Self.failed, Self.done])
        stage.waits.pass(1)
        #expect(stage.told == ["left 2"] && stage.waits.count == 0, "at its time: \(stage.told)")
        stage.show([Self.failed])
        stage.waits.pass(60)
        #expect(stage.told == ["left 2"] && stage.stack.toasts.map(\.says) == [Self.failed], "a failure stays until it is closed")
    }

    @Test func aResultThatGoesOrChangesFirstWaitsNoLonger() {
        let stage = Stage()
        stage.show([Self.done])
        stage.show([])
        #expect(stage.waits.count == 0)
        stage.show([Self.done], from: 5)
        stage.show([Self.failed], from: 5)
        #expect(stage.waits.count == 0)
        stage.waits.pass(60)
        #expect(stage.told.isEmpty)
    }

    @Test func thePointerOverAResultKeepsIt() {
        let stage = Stage()
        stage.show([Self.done])
        let toast = stage.stack.toasts[0]
        Hover.put(over: toast, true)
        stage.waits.pass(Look.Timing.toastStays + 30)
        #expect(stage.told.isEmpty && stage.stack.toasts == [toast], "it left under the pointer: \(stage.told)")
        Hover.put(over: toast, true)
        #expect(stage.told.isEmpty)
        Hover.put(over: toast, false)
        #expect(stage.told == ["left 1"], "the pointer gone, it stays: \(stage.told)")
        Hover.put(over: toast, true)
        Hover.put(over: toast, false)
        #expect(stage.told == ["left 1"], "it left twice")
    }

    @Test func thePointerComingAndGoingBeforeItsTimeChangesNothing() {
        let stage = Stage()
        stage.show([Self.done])
        Hover.put(over: stage.stack.toasts[0], true)
        Hover.put(over: stage.stack.toasts[0], false)
        #expect(stage.told.isEmpty)
        stage.waits.pass(Look.Timing.toastStays)
        #expect(stage.told == ["left 1"])
    }

    // MARK: Motion

    @Test func oneComesFadingInAsItRisesAndGoesFadingOut() throws {
        let stage = Stage(reduced: false)
        #expect(stage.stack.isHidden, "holding no toast, the stack lies over its place")
        stage.show([Self.failed])
        #expect(!stage.stack.isHidden)
        let first = stage.stack.toasts[0], came = try #require(first.layer?.animation(forKey: ToastStack.arriveKey) as? CAAnimationGroup)
        let parts = try #require(came.animations as? [CABasicAnimation])
        #expect(came.duration == Look.Timing.toastIn && parts.map(\.keyPath) == ["opacity", "transform.translation.y"])
        #expect(parts[0].fromValue as? Double == 0 && parts[0].toValue as? Double == 1 && parts[1].fromValue as? Double == -ToastMeasure.rise && parts[1].toValue as? Double == 0)
        #expect(first.layer?.animation(forKey: ToastStack.slideKey) == nil)
        stage.show([Self.failed, Self.done])
        let second = stage.stack.toasts[1], slid = try #require(first.layer?.animation(forKey: ToastStack.slideKey) as? CABasicAnimation)
        #expect(slid.keyPath == "transform.translation.y" && abs((slid.fromValue as? Double ?? 0) + 68) <= ToastMeasure.rise && slid.toValue as? Double == 0 && slid.duration == Look.Timing.slide, "the older one slides from \(String(describing: slid.fromValue))")
        #expect(second.layer?.animation(forKey: ToastStack.arriveKey) != nil && second.layer?.animation(forKey: ToastStack.slideKey) == nil)
        stage.show([Self.failed])
        let went = try #require(second.layer?.animation(forKey: ToastStack.leaveKey) as? CABasicAnimation)
        #expect(went.keyPath == "opacity" && went.toValue as? Double == 0 && went.duration == Look.Timing.toastOut)
        #expect(second.superview === stage.stack && second.alphaValue == 0 && stage.stack.toasts == [first], "it is gone before its fade ended")
        #expect(near(first.frame.minY, 16) && abs(((first.layer?.animation(forKey: ToastStack.slideKey) as? CABasicAnimation)?.fromValue as? Double ?? 0) - 68) <= ToastMeasure.rise)
        stage.stack.settle()
        #expect(second.superview == nil && first.superview === stage.stack)
        stage.stack.settle()
        #expect(first.superview === stage.stack)
        stage.show([])
        #expect(!stage.stack.isHidden, "the stack hid a toast that is still fading out")
        stage.stack.settle()
        #expect(stage.stack.isHidden && stage.stack.subviews.isEmpty)
    }

    @Test func aToastThatGrowsMovesOnlyThoseAboveItAndWhatComesAtOnceDoesNotMove() throws {
        let stage = Stage(reduced: false)
        stage.show([Self.failed, Self.working])
        let (older, newest) = (stage.stack.toasts[0], stage.stack.toasts[1])
        [older, newest].forEach { $0.layer?.removeAllAnimations() }
        stage.show([Self.failed, Toast.Says(.failed, words: Self.sentences[2], action: "Try again")])
        let lines = try #require(Self.lines(newest)), rows = ToastLines.rows(newest.said[0], at: Double(lines.frame.width))
        #expect(stage.stack.toasts == [older, newest] && rows > 1 && near(newest.frame, NSRect(x: 444, y: 16, width: 340, height: 22 + ToastMeasure.words.lineHeight * Double(rows))), "grown to \(rows) rows it stands at \(newest.frame)")
        #expect(newest.layer?.animationKeys() == nil, "the toast that grew moved: \(newest.layer?.animationKeys() ?? [])")
        let slid = try #require(older.layer?.animation(forKey: ToastStack.slideKey) as? CABasicAnimation)
        #expect(near(older.frame.minY, newest.frame.maxY + 8) && slid.fromValue as? Double == 60 - Double(newest.frame.height), "the one above stands \(older.frame.minY - newest.frame.maxY) pt over it, sliding from \(String(describing: slid.fromValue))")
        stage.stack.show([], atOnce: true)
        #expect(older.superview == nil && newest.superview == nil, "what goes at once fades")
        stage.stack.show([ToastStack.Item(id: 9, says: Self.done)], atOnce: true)
        #expect(stage.stack.toasts[0].layer?.animationKeys() == nil, "what comes at once fades in")
        stage.show([Self.done, Self.failed], from: 9)
        #expect(stage.stack.toasts[1].layer?.animation(forKey: ToastStack.arriveKey) != nil, "after one shown at once the next came with no motion")
    }

    @Test func aToastThatIsGoingTakesNoClick() {
        let stage = Stage(reduced: false)
        stage.show([Self.done])
        let toast = stage.stack.toasts[0], at = NSPoint(x: toast.frame.midX, y: toast.frame.midY)
        #expect(stage.stack.hitTest(at) != nil)
        stage.show([])
        #expect(toast.superview === stage.stack && stage.stack.hitTest(at) == nil, "a click on a toast fading out reaches \(String(describing: stage.stack.hitTest(at)))")
        ControlsTests.press(toast.action)
        ControlsTests.press(toast.close)
        #expect(stage.told.isEmpty, "a button of a toast fading out told \(stage.told)")
    }

    /// With motion reduced a toast only fades, in and out over the same times, and nothing travels: no rise as it comes, no
    /// slide as the one under it goes.
    @Test func withMotionReducedAToastOnlyFades() throws {
        let stage = Stage(reduced: true)
        stage.show([Self.failed])
        stage.show([Self.failed, Self.done])
        let toasts = stage.stack.toasts
        for toast in toasts {
            let arrive = try #require(toast.layer?.animation(forKey: ToastStack.arriveKey) as? CAAnimationGroup, "a toast comes at once")
            #expect(arrive.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath } == ["opacity"] && arrive.duration == Look.Timing.toastIn, "a toast travels as it comes")
        }
        stage.show([Self.failed])
        let leave = try #require(toasts[1].layer?.animation(forKey: ToastStack.leaveKey) as? CABasicAnimation, "a toast goes at once")
        #expect(leave.keyPath == "opacity" && leave.duration == Look.Timing.toastOut && toasts[1].superview != nil)
        stage.stack.settle()
        #expect(toasts[1].superview == nil && toasts[0].layer?.animation(forKey: ToastStack.slideKey) == nil && near(toasts[0].frame.minY, 16), "the toast left slid")
    }

    // MARK: Clicks and keys

    @Test func itsButtonsTellWhichItemsWasPressed() {
        let stage = Stage()
        stage.show([Self.failed, Self.working], from: 7)
        ControlsTests.press(stage.stack.toasts[1].action)
        ControlsTests.press(stage.stack.toasts[0].action)
        ControlsTests.press(stage.stack.toasts[0].close)
        #expect(stage.told == ["action 8", "action 7", "close 7"])
    }

    /// A view that counts the presses that reach it.
    final class Under: NSView {
        var presses = 0

        override func mouseDown(with _: NSEvent) {
            presses += 1
        }
    }

    @Test func onlyItsToastsAreHitAndNothingOfItTakesTheKeys() throws {
        let stage = Stage(), under = Under(frame: stage.stack.frame)
        under.addSubview(stage.stack)
        stage.show([Self.failed, Self.working])
        let old = stage.stack.toasts[0], new = stage.stack.toasts[1]
        for point in [NSPoint(x: 100, y: 100), NSPoint(x: 440, y: 40), NSPoint(x: 600, y: 80), NSPoint(x: 600, y: 10), NSPoint(x: 790, y: 40), NSPoint(x: 600, y: 148)] {
            #expect(under.hitTest(point) === under, "a click beside the toasts at \(point) reaches \(String(describing: under.hitTest(point)))")
        }
        let body = try #require(under.hitTest(NSPoint(x: 460, y: 44)))
        #expect(body === new || body.isDescendant(of: new), "a click on the newest reaches \(body)")
        let above = try #require(under.hitTest(NSPoint(x: 460, y: 108)))
        #expect(above === old || above.isDescendant(of: old), "a click on the older reaches \(above)")
        let stop = Self.box(new.action, in: new)
        #expect(under.hitTest(NSPoint(x: Double(new.frame.minX + stop.midX), y: Double(new.frame.minY + stop.midY))) === new.action)
        #expect(!stage.stack.acceptsFirstResponder && !new.acceptsFirstResponder && !body.acceptsFirstResponder)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 460, y: 44), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        body.mouseDown(with: down)
        #expect(under.presses == 0, "a click on a toast went on to what is under it")
        under.mouseDown(with: down)
        #expect(under.presses == 1)
    }
}
