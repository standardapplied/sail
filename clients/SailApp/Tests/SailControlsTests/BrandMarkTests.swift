import AppKit
@testable import SailControls
import SailLook
import Testing

/// Sail's mark: the design's paths, strokes and inks in both presentations and both looks, drawn
/// upright; its label the eyebrow and its VoiceOver words; Mast's cycle, whole; and still under
/// Reduce Motion. In `ControlsTests`, which runs serialized, since these set `Motion.shared`.
extension ControlsTests {
    struct Frames: Equatable, CustomStringConvertible {
        let path: String
        let values: [Double]
        let times: [Double]
        let eased: Bool
        let duration: Double

        var description: String {
            "\(path) \(values) at \(times)\(eased ? " eased" : "") over \(duration) s"
        }
    }

    static func frames(_ animation: CAAnimation?) -> [Frames] {
        if let group = animation as? CAAnimationGroup { return (group.animations ?? []).flatMap { frames($0) } }
        guard let keyframes = animation as? CAKeyframeAnimation else { return [] }
        func points(_ function: CAMediaTimingFunction) -> [Float] {
            (1 ... 2).flatMap { index in
                var point: [Float] = [0, 0]
                function.getControlPoint(at: index, values: &point)
                return point
            }
        }
        let ease = [BrandCycle.ease.x1, BrandCycle.ease.y1, BrandCycle.ease.x2, BrandCycle.ease.y2].map { Float($0) }
        let functions = keyframes.timingFunctions ?? []
        return [Frames(
            path: keyframes.keyPath ?? "", values: (keyframes.values ?? []).compactMap { ($0 as? NSNumber)?.doubleValue },
            times: (keyframes.keyTimes ?? []).map(\.doubleValue), eased: !functions.isEmpty && functions.allSatisfy { points($0) == ease }, duration: keyframes.duration
        )]
    }

    static func shown(_ mark: BrandMark) -> NSWindow {
        let content = NSView(frame: NSRect(origin: .zero, size: mark.intrinsicContentSize))
        content.wantsLayer = true
        let window = NSWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        mark.frame = content.bounds
        content.addSubview(mark)
        window.orderFront(nil)
        content.layoutSubtreeIfNeeded()
        return window
    }

    static func channels(_ tint: Tint) -> [Double] {
        [Double(tint.rgb.red), Double(tint.rgb.green), Double(tint.rgb.blue)]
    }

    /// One cycle of 1.8 s, repeating, each step eased in and out: the sigma's end drawn by 45 %, held
    /// to 70 %, its start following it off; its opacity .35, full, full, .35; the line's .2, full, .2.
    @Test func theMarksCycleIsMastsWhole() throws {
        #expect([Look.Timing.draw, Look.Timing.drawn, Look.Timing.held] == [1.8, 0.45, 0.7])
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let mark = BrandMark(.drawing(label: nil), look: .light, mono: try Self.mono())
        let window = Self.shown(mark)
        defer { window.orderOut(nil) }
        let draw = try #require(mark.sigma.animation(forKey: BrandMark.drawKey)), flare = try #require(mark.line.animation(forKey: BrandMark.drawKey))
        let sigma = [0, 0.45, 0.7, 1.0]
        #expect(Self.frames(draw) == [
            Frames(path: "strokeEnd", values: [0, 1, 1, 1], times: sigma, eased: true, duration: 1.8),
            Frames(path: "strokeStart", values: [0, 0, 0, 1], times: sigma, eased: true, duration: 1.8),
            Frames(path: "opacity", values: [0.35, 1, 1, 0.35], times: sigma, eased: true, duration: 1.8),
        ])
        #expect(Self.frames(flare) == [Frames(path: "opacity", values: [0.2, 1, 0.2], times: [0, 0.45, 1], eased: true, duration: 1.8)])
        for animation in [draw, flare] {
            #expect(animation.duration == 1.8 && animation.repeatCount == .infinity && animation.speed == 1, "\(animation) is not one repeating 1.8 s cycle")
        }
    }

    /// Under Reduce Motion the drawing mark is whole and still: no animation on any of its layers,
    /// the sigma drawn end to end and both at full opacity; it draws again once motion is back, and
    /// holds still again live. Held at a point of its cycle (the kit's shots), it stands there.
    @Test func reduceMotionLeavesTheMarkStill() throws {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = true
        let mark = BrandMark(.drawing(label: "Connecting"), look: .dark, mono: try Self.mono())
        let window = Self.shown(mark)
        defer { window.orderOut(nil) }
        func animated() -> [String] {
            [mark.glyph.layer, mark.stage, mark.tile, mark.sigma, mark.line].flatMap { $0?.animationKeys() ?? [] }
        }
        func whole() -> Bool {
            mark.sigma.strokeStart == 0 && mark.sigma.strokeEnd == 1 && mark.sigma.opacity == 1 && mark.line.opacity == 1
        }
        #expect(animated().isEmpty && whole(), "shown under Reduce Motion the mark moves: \(animated())")
        motion.reduced = false
        #expect(mark.isDrawing, "motion back, the mark does not draw")
        motion.reduced = true
        #expect(animated().isEmpty && whole(), "Reduce Motion turned on live left \(animated())")
        mark.held = 0.85
        let held = try #require(mark.sigma.animation(forKey: BrandMark.drawKey))
        #expect(held.speed == 0 && abs(held.timeOffset - 0.85 * 1.8) < 1e-9, "held at 85 % the mark is at speed \(held.speed), \(held.timeOffset) s in")
        motion.reduced = false
        let still = BrandMark(.still, look: .dark, mono: try Self.mono())
        let other = Self.shown(still)
        defer { other.orderOut(nil) }
        #expect(!still.isDrawing, "the still mark moves")
    }

    /// Held at a point of its cycle and then let go, the mark draws itself again from the start of
    /// its cycle, at full speed.
    @Test func aHeldMarkLetGoDrawsAgain() throws {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let mark = BrandMark(.drawing(label: nil), look: .light, mono: try Self.mono())
        let window = Self.shown(mark)
        defer { window.orderOut(nil) }
        mark.held = 0.45
        mark.held = nil
        for (name, layer) in [("sigma", mark.sigma), ("line", mark.line)] {
            let animation = try #require(layer.animation(forKey: BrandMark.drawKey), "let go, the \(name) has no animation")
            #expect(animation.speed == 1 && animation.timeOffset == 0, "let go, the \(name) runs at speed \(animation.speed), \(animation.timeOffset) s in")
        }
    }

    /// The drawing mark moves only while it can be seen: hidden, under a hidden ancestor (a pane
    /// not chosen) or out of its window it has no animation, and shown again it draws; so does one
    /// made under a hidden pane, as a launch onto Workspaces makes it, once the pane is shown.
    @Test func theMarkDrawsOnlyWhileItCanBeSeen() throws {
        let motion = Motion.shared, was = motion.reduced
        defer { motion.reduced = was }
        motion.reduced = false
        let mark = BrandMark(.drawing(label: nil), look: .light, mono: try Self.mono())
        let window = Self.shown(mark)
        defer { window.orderOut(nil) }
        let pane = try #require(mark.superview)
        func animated() -> [String] {
            [mark.sigma, mark.line].flatMap { $0.animationKeys() ?? [] }
        }
        #expect(mark.isDrawing, "shown, the mark does not draw")
        mark.isHidden = true
        #expect(animated().isEmpty, "hidden, the mark keeps \(animated())")
        mark.isHidden = false
        #expect(mark.isDrawing, "shown again, the mark does not draw")
        pane.isHidden = true
        #expect(animated().isEmpty, "under a hidden pane, the mark keeps \(animated())")
        pane.isHidden = false
        #expect(mark.isDrawing, "its pane shown again, the mark does not draw")
        pane.isHidden = true
        let born = BrandMark(.drawing(label: nil), look: .light, mono: try Self.mono())
        pane.addSubview(born)
        #expect(born.sigma.animationKeys() == nil && born.line.animationKeys() == nil, "made under a hidden pane, the mark draws")
        pane.isHidden = false
        #expect(born.isDrawing, "made under a hidden pane, as a launch makes it, and then shown, the mark does not draw")
        mark.removeFromSuperview()
        #expect(animated().isEmpty, "out of its window, the mark keeps \(animated())")
    }

    /// The mark is placed by what it draws, wherever its view stands and however wide: the sigma on
    /// whole backing pixels, 44 pt, its box's centre the view's within half a backing pixel; the
    /// label's ink (its capitals, not the letter-spacing after the last) about the view's centre, and
    /// the sigma's where Mast's stands in its box, its 14 to 80 stroked at 15 (``mastLogo``), as
    /// AppKit draws them at 1x and 2x, within half a backing pixel, or half a drawn pixel where that
    /// is coarser.
    @Test(arguments: [(0.0, 203.0), (0.5, 203.0), (0.0, 440.0), (0.5, 441.0)])
    func theMarkIsCentredByWhatItDraws(_ x: Double, _ width: Double) throws {
        let mark = BrandMark(.drawing(label: "Asking who is signed in"), look: .light, mono: try Self.mono())
        let height = Double(mark.intrinsicContentSize.height)
        mark.setFrameSize(NSSize(width: x + width, height: height))
        let backdrop = Backdrop(.white, holding: mark)
        mark.frame = NSRect(x: x, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = backdrop
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        backdrop.layoutSubtreeIfNeeded()
        let pixels = Double(window.backingScaleFactor), centre = x + width / 2
        let sigma = window.convertToBacking(mark.convert(mark.glyph.frame, to: nil)), whole = window.convertToBacking(mark.convert(mark.bounds, to: nil))
        let edges = [sigma.minX, sigma.maxX, sigma.minY, sigma.maxY].map { Double($0) }
        #expect(
            edges.allSatisfy { $0 == $0.rounded() } && Double(sigma.width) == 44 * pixels && abs(Double(sigma.midX - whole.midX)) <= 0.5,
            "at \(x) and \(width) pt wide the sigma's backing pixels are \(sigma), the view's \(whole)"
        )
        let across = stride(from: 0, to: Self.numbers(Self.mastLogo.sigma).count, by: 2).map { Self.numbers(Self.mastLogo.sigma)[$0] }
        let stroke: Double = Self.numbers(Self.mastLogo.sigmaWidth)[0], left: Double = (across.min() ?? 0) - stroke / 2, right: Double = (across.max() ?? 0) + stroke / 2
        let sigmaOff: Double = (left + right) / 2 * 44 / 100 - 22
        let sigmaBand = NSRect(x: 0, y: 0, width: x + width, height: 44), labelBand = NSRect(x: 0, y: 44, width: x + width, height: height - 44)
        let bands: [(String, NSRect, Double)] = [("sigma", sigmaBand, sigmaOff), ("label", labelBand, 0)]
        for scale in [1.0, 2.0] {
            for (name, band, off) in bands {
                let ink = try #require(backdrop.ink(in: band, darkerThan: 3 * (255 - 16), scale: scale), "at \(scale)x the \(name) drew nothing")
                #expect(abs(Double(ink.midX) - centre - off) <= 0.5 / min(pixels, scale), "at \(x) and \(width) pt wide, drawn at \(scale)x, the \(name)'s ink \(ink) is \(Double(ink.midX) - centre) from the view's centre, not \(off)")
            }
        }
    }

    /// The mark at 44 pt: the 34/150 tile in `inverse` under the sigma in `onInverse`, or no tile and the sigma in
    /// `textSecondary`; its short line in flare at its full strength either way, as the iPhone draws it; round caps and joins (its numbers are
    /// Mast's, ``theMarkIsMastsNumberForNumber(_:)``); drawing, the line above the sigma as drawn, not
    /// under it.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theMarkIsSailsMark(_ name: String, _ look: Look) throws {
        for presentation in [BrandMark.Presentation.still, .drawing(label: nil)] {
            let mark = BrandMark(presentation, look: look, mono: try Self.mono())
            let window = Self.shown(mark)
            defer { window.orderOut(nil) }
            let still = presentation == .still
            #expect(mark.tile.isHidden == !still, "\(name) \(presentation): the tile is \(mark.tile.isHidden ? "hidden" : "shown")")
            let tile = try #require(mark.tile.path), lineY = still ? 33 * 44.0 / 150 : 8 * 44.0 / 100
            #expect(mark.tile.fillColor == NSColor(Tint(look.inverse)).cgColor && near(tile.boundingBox, CGRect(x: 0, y: 0, width: 44, height: 44)))
            #expect(mark.sigma.strokeColor == (still ? NSColor(Tint(look.onInverse)).cgColor : NSColor(look.textSecondary).cgColor), "\(name) \(presentation): the sigma's ink")
            #expect(mark.line.strokeColor == NSColor(Tint(Look.flare)).cgColor, "\(name) \(presentation): the line's ink")
            for shape in [mark.sigma, mark.line] {
                #expect(shape.lineCap == .round && shape.lineJoin == .round && shape.fillColor == nil)
            }
            window.orderOut(nil)
            guard !still else { continue }
            let canvas = NSColor(Tint(look.surface)), accent = Self.channels(Tint(Look.flare))
            let top = Self.colour(mark, on: canvas, at: NSPoint(x: 22, y: lineY), scale: 2), bottom = Self.colour(mark, on: canvas, at: NSPoint(x: 22, y: 44 - lineY), scale: 2)
            #expect(top.near(accent) && !bottom.near(accent), "\(name) \(presentation): the line is drawn at \(top) above and \(bottom) below (flipped \(mark.stage.contentsAreFlipped()), stage \(mark.stage.frame), glyph \(mark.glyph.frame))")
        }
    }

    /// The drawing mark's label is the eyebrow (the `eyebrow` style, 12 pt capitals, its tracking, `textTertiary`)
    /// 16 pt under the mark, its line 16 pt tall (the mono face's ascent and descent at 12 pt, each rounded), and
    /// VoiceOver's status in its own words; with none it is a busy indicator; still, the image "Sail".
    @Test func theLabelIsTheEyebrowAndWhatVoiceOverSays() throws {
        let mono = try Self.mono()
        let labelled = BrandMark(.drawing(label: "Asking who is signed in"), look: .light, mono: mono)
        let text = try #require(labelled.labelText)
        let font = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(text.string == "ASKING WHO IS SIGNED IN" && font.pointSize == 11 && font.fontName == "JetBrainsMono-Medium")
        #expect(text.attribute(.kern, at: 0, effectiveRange: nil) as? Double == 0.08 * 11)
        #expect(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(Look.light.textTertiary))
        #expect(labelled.intrinsicContentSize.height == 44 + 16 + 14 && labelled.intrinsicContentSize.width >= 44)
        #expect(labelled.accessibilityRole() == .progressIndicator && labelled.accessibilityLabel() == "Asking who is signed in")
        let bare = BrandMark(.drawing(label: nil), side: 28, look: .light, mono: mono)
        #expect(bare.labelText == nil && bare.intrinsicContentSize == NSSize(width: 28, height: 28) && bare.accessibilityLabel() == "Busy")
        let still = BrandMark(.still, look: .light, mono: mono)
        #expect(still.accessibilityRole() == .image && still.accessibilityLabel() == "Sail" && still.labelText == nil)
    }
}
