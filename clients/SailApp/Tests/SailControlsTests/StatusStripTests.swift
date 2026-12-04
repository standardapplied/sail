import AppKit
@testable import SailControls
import SailLook
import Testing

/// The status strip at a tab's foot: shown only while it has a line to say, its progress line at
/// the share done, its one action and its close button at its trailing end, its words in the error
/// ink when they say what went wrong, a new look taken where it stands, mirrored right to left.
@MainActor @Suite struct StatusStripTests {
    static func strip(_ look: Look = .light) -> StatusStrip {
        let strip = StatusStrip(look: look)
        strip.frame = NSRect(x: 0, y: 0, width: 800, height: StatusStrip.height)
        return strip
    }

    static func ink(_ strip: StatusStrip) -> NSColor? {
        strip.words.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    @Test func itShowsOnlyTheLineItIsGiven() throws {
        let strip = Self.strip()
        #expect(strip.isHidden)
        strip.show(StatusStrip.Line(words: "Copying 3 of 12 to docs · 41 MB of 120 MB", progress: 0.25, action: "Stop"))
        strip.layoutSubtreeIfNeeded()
        #expect(!strip.isHidden && !strip.action.isHidden && strip.action.title == "Stop" && strip.close.isHidden)
        #expect(Self.ink(strip) == NSColor(Look.light.textSecondary))
        let line = try #require(strip.progress)
        line.layout()
        #expect(line.frame == NSRect(x: 0, y: 0, width: 800, height: 2) && abs(Double(line.bar.bounds.width) - 200) < 0.5, "the line stands at \(line.bar.bounds.width) of \(line.frame)")
        #expect(line.bar.animation(forKey: "grow") == nil, "a known share moves by itself")
        #expect(abs(Double(strip.action.frame.maxX) - 788) < 0.5 && abs(Double(strip.action.frame.midY) - 16) < 0.5, "Stop stands at \(strip.action.frame)")
        strip.show(StatusStrip.Line(words: "Copying 6 of 12 to docs · 82 MB of 120 MB", progress: 0.5, action: "Stop"))
        #expect(strip.progress === line && abs(Double(line.bar.bounds.width) - 400) < 0.5, "the line was made again, or stands at \(line.bar.bounds.width)")
        strip.show(StatusStrip.Line(words: "Copied 12 items to docs"))
        #expect(!strip.isHidden && strip.progress == nil && line.superview == nil && strip.action.isHidden && strip.close.isHidden)
        strip.show(StatusStrip.Line(words: "Lost harbor for 2 minutes. Nothing was added.", wrong: true, action: "Try Again", closes: true))
        strip.layoutSubtreeIfNeeded()
        #expect(Self.ink(strip) == NSColor(Tint(Look.light.error)) && strip.action.title == "Try Again" && !strip.close.isHidden)
        #expect(abs(Double(strip.close.frame.maxX) - 788) < 0.5 && abs(Double(strip.action.frame.maxX) - Double(strip.close.frame.minX) + 8) < 0.5, "\(strip.action.frame) \(strip.close.frame)")
        strip.show(nil)
        #expect(strip.isHidden && strip.line == nil)
    }

    static func moves(_ strip: StatusStrip) -> [CAAnimationGroup?] {
        [strip.layer, strip.raised.layer].map { $0?.animation(forKey: StatusStrip.moveKey) as? CAAnimationGroup }
    }

    /// It comes fading in as it rises, with its shadow, over a fade's time; a line after a line
    /// moves nothing; it leaves the way it came, its last words drawn and its buttons dead until
    /// it is gone, and only then is it hidden. A line said while it leaves keeps it.
    @Test func itComesAndGoesFadingWithItsShadowAndNeverPops() throws {
        let motion = Motion.shared, was = motion.reduced
        motion.reduced = false
        defer { motion.reduced = was }
        let strip = Self.strip(), failed = StatusStrip.Line(words: "No room.", wrong: true, action: "Try Again", closes: true)
        strip.wantsLayer = true
        var pressed = 0
        strip.onAction = { pressed += 1 }
        strip.onClose = { pressed += 1 }
        #expect(strip.raised.isHidden && strip.raised.depth == .raised)
        strip.show(failed)
        let coming = Self.moves(strip)
        #expect(!strip.isHidden && !strip.raised.isHidden && coming.allSatisfy { $0?.duration == Look.Timing.fade && $0?.isRemovedOnCompletion == true }, "it came with \(coming)")
        let paths = coming[0]?.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath } ?? [], rise = coming[0]?.animations?.last as? CABasicAnimation
        #expect(paths == ["opacity", "transform.translation.y"] && rise?.fromValue as? Double == StatusStrip.rise && rise?.toValue as? Double == 0, "it comes by \(paths) from \(String(describing: rise?.fromValue))")
        [strip.layer, strip.raised.layer].forEach { $0?.removeAnimation(forKey: StatusStrip.moveKey) }
        strip.show(StatusStrip.Line(words: "No room at all.", wrong: true, action: "Try Again", closes: true))
        #expect(Self.moves(strip) == [nil, nil], "a line after a line moved it")
        strip.show(nil)
        let leaving = Self.moves(strip), sink = leaving[0]?.animations?.last as? CABasicAnimation
        #expect(strip.line == nil && !strip.isHidden && !strip.raised.isHidden && strip.words.string == "No room at all.", "it popped away: hidden \(strip.isHidden), drawing \(strip.words.string)")
        #expect(leaving.allSatisfy { $0?.duration == Look.Timing.fade && $0?.isRemovedOnCompletion == false } && sink?.toValue as? Double == StatusStrip.rise, "it leaves with \(leaving)")
        #expect(strip.action.sendAction(strip.action.action, to: strip.action.target) && strip.close.sendAction(strip.close.action, to: strip.close.target) && pressed == 0, "a button pressed while it leaves acted")
        strip.settle()
        #expect(strip.isHidden && strip.raised.isHidden && Self.moves(strip) == [nil, nil] && strip.words.string.isEmpty)
        strip.show(failed)
        strip.show(nil)
        strip.show(failed)
        strip.settle()
        #expect(!strip.isHidden && !strip.raised.isHidden && Self.moves(strip).allSatisfy { $0?.isRemovedOnCompletion == true }, "the end of a leaving it came back from hid it or stopped its coming")
        #expect(strip.action.sendAction(strip.action.action, to: strip.action.target) && pressed == 1)
    }

    /// With motion reduced nothing moves: it is there, and gone, at once.
    @Test func withMotionReducedItIsThereAndGoneAtOnce() {
        let motion = Motion.shared, was = motion.reduced
        motion.reduced = true
        defer { motion.reduced = was }
        let strip = Self.strip()
        strip.wantsLayer = true
        strip.show(StatusStrip.Line(words: "Copied 12 items to docs"))
        #expect(!strip.isHidden && !strip.raised.isHidden && Self.moves(strip) == [nil, nil])
        strip.show(nil)
        #expect(strip.isHidden && strip.raised.isHidden && Self.moves(strip) == [nil, nil])
    }

    @Test func itsButtonsSayWhichWasPressed() {
        let strip = Self.strip()
        var pressed: [String] = []
        strip.onAction = { pressed.append("action") }
        strip.onClose = { pressed.append("close") }
        strip.show(StatusStrip.Line(words: "No room.", wrong: true, action: "Try Again", closes: true))
        strip.action.performClick(nil)
        strip.close.performClick(nil)
        #expect(pressed == ["action", "close"])
    }

    @Test func aNewLookIsTakenWhereItStands() throws {
        let strip = Self.strip()
        strip.show(StatusStrip.Line(words: "Copying 1 of 2 to docs · 1 MB of 4 MB", progress: 0.25, action: "Stop"))
        strip.look = .dark
        strip.layoutSubtreeIfNeeded()
        let line = try #require(strip.progress)
        line.layout()
        #expect(line.ink == SpinnerInk.working(.dark).arc && abs(Double(line.bar.bounds.width) - 200) < 0.5, "the line kept the old look, or lost its share")
        #expect(strip.action.look == .dark && strip.close.look == .dark && strip.raised.look == .dark && Self.ink(strip) == NSColor(Look.dark.textSecondary))
        #expect(strip.line?.action == "Stop" && !strip.isHidden)
    }

    @Test func rightToLeftItsControlsStandAtTheOtherEnd() {
        let strip = Self.strip()
        strip.userInterfaceLayoutDirection = .rightToLeft
        strip.show(StatusStrip.Line(words: "No room.", wrong: true, action: "Try Again", closes: true))
        strip.layoutSubtreeIfNeeded()
        #expect(abs(Double(strip.close.frame.minX) - 12) < 0.5 && abs(Double(strip.action.frame.minX) - Double(strip.close.frame.maxX) - 8) < 0.5, "\(strip.action.frame) \(strip.close.frame)")
    }

    @Test func aProgressLineOfNoKnownShareReachesAsFarAsItDid() {
        let line = ProgressLine(look: .light)
        line.frame = NSRect(x: 0, y: 0, width: 200, height: 2)
        line.layout()
        #expect(abs(Double(line.bar.bounds.width) - 188) < 0.5)
        line.fraction = 1.5
        #expect(abs(Double(line.bar.bounds.width) - 200) < 0.5, "a share past the whole draws past it")
        line.fraction = nil
        #expect(abs(Double(line.bar.bounds.width) - 188) < 0.5)
    }
}
