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
        #expect(strip.action.look == .dark && strip.close.look == .dark && Self.ink(strip) == NSColor(Look.dark.textSecondary))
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
