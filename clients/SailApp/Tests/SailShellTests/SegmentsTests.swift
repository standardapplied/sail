import AppKit
@testable import SailControls
import SailLook
import Testing

/// The segmented control New session's Form, New project's Size and How you work share: equal
/// segments as wide as the longest word, mirrored right to left, a click choosing another while it
/// is enabled, its words faint while it is not.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SegmentsTests {
    static func segments() -> Segments<String> {
        let segments = Segments(["Terminal", "Chat"], chosen: "Terminal", height: 22, look: .light) { $0 }
        #expect(segments.fittingSize.height == 22, "before its frame it is \(segments.fittingSize.height) pt tall")
        segments.frame = NSRect(x: 0, y: 0, width: Double(segments.fittingSize.width), height: 22)
        return segments
    }

    static func click(_ segments: Segments<String>, _ index: Int) throws {
        let window = NSWindow(contentRect: segments.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView?.addSubview(segments)
        segments.mouseDown(with: try event(.leftMouseDown, index, segments))
        segments.mouseUp(with: try event(.leftMouseUp, index, segments))
    }

    @Test func eachSegmentIsAsWideAsTheLongestWordAndMirrors() {
        let segments = Self.segments()
        let widest = ceil(Double(NSAttributedString(string: "Terminal", attributes: [.font: NSFont.interface(.small.weighted(.medium))]).size().width))
        #expect(Double(segments.fittingSize.width) == 2 * (widest + 16) + 4)
        let rects = segments.rects
        #expect(rects.count == 2 && rects[0].width == rects[1].width && rects[0].minX == 2 && rects[0].maxX == rects[1].minX)
        segments.userInterfaceLayoutDirection = .rightToLeft
        #expect(segments.rects[0].maxX == segments.frame.width - 2 && segments.rects[0].minX > segments.rects[1].minX)
    }

    @Test func aClickChoosesAnotherWhileEnabled() throws {
        let segments = Self.segments()
        var told: [String] = []
        segments.onChoose = { told.append($0) }
        try Self.click(segments, 0)
        #expect(told.isEmpty, "a click on the chosen segment told a choice")
        segments.isEnabled = false
        try Self.click(segments, 1)
        #expect(told.isEmpty && segments.chosen == "Terminal", "a disabled control chose")
        segments.isEnabled = true
        try Self.click(segments, 1)
        #expect(told == ["Chat"] && segments.chosen == "Chat")
    }

    /// Each segment, pressed by VoiceOver or the drive, chooses its choice as a click does, and nothing while the control is off.
    @Test func aSegmentPressedChoosesItWhileEnabled() {
        let segments = Self.segments()
        var told: [String] = []
        segments.onChoose = { told.append($0) }
        segments.isEnabled = false
        #expect(!segments.buttons[1].accessibilityPerformPress() && told.isEmpty)
        segments.isEnabled = true
        #expect(segments.buttons[1].accessibilityPerformPress() && told == ["Chat"] && segments.chosen == "Chat")
        #expect(segments.buttons[1].accessibilityPerformPress() && told == ["Chat"], "the chosen one pressed again tells nothing")
    }

    /// A press begun on one segment and let go over another chooses nothing, as a button pressed
    /// and let go off it is not clicked.
    @Test func aPressLetGoOverAnotherSegmentChoosesNothing() throws {
        let segments = Self.segments()
        var told: [String] = []
        segments.onChoose = { told.append($0) }
        try Self.click(segments, 0)
        segments.mouseDown(with: try Self.event(.leftMouseDown, 0, segments))
        segments.mouseDragged(with: try Self.event(.leftMouseDragged, 1, segments))
        segments.mouseUp(with: try Self.event(.leftMouseUp, 1, segments))
        #expect(told.isEmpty && segments.chosen == "Terminal", "a press begun on Terminal and let go over Chat chose \(told)")
    }

    /// A pointer event of `type` over segment `index`, in `segments`' window.
    static func event(_ type: NSEvent.EventType, _ index: Int, _ segments: Segments<String>) throws -> NSEvent {
        let rect = segments.rects[index]
        return try #require(NSEvent.mouseEvent(
            with: type, location: segments.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: segments.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
    }

    /// The colour `segments` draws just inside segment `index`'s corner, away from its word.
    static func ground(_ segments: Segments<String>, _ index: Int) throws -> [Double] {
        let image = try #require(segments.bitmapImageRepForCachingDisplay(in: segments.bounds))
        segments.cacheDisplay(in: segments.bounds, to: image)
        let rect = segments.rects[index], scale = Double(image.pixelsWide) / Double(segments.bounds.width)
        let colour = try #require(image.colorAt(x: Int((Double(rect.minX) + 4) * scale), y: Int((Double(rect.minY) + 3) * scale))?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent, colour.alphaComponent].map { Double($0) }
    }

    /// A segment under the pointer has its word one step brighter and nothing else, as Mast's
    /// toggle: no fill; pressed it stays so while the pointer stays on it, and dragged off the
    /// press lets go; the chosen one keeps its thumb; disabled, none answers.
    @Test(arguments: [Segments<String>.Style.pane, .menu])
    func aSegmentUnderThePointerTurnsOnlyItsWord(_ style: Segments<String>.Style) throws {
        let look = Look.light, segments = Segments(["Terminal", "Chat"], chosen: "Terminal", height: 22, style: style, look: look) { $0 }
        segments.frame = NSRect(x: 0, y: 0, width: Double(segments.fittingSize.width), height: 22)
        let window = NSWindow(contentRect: segments.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView?.addSubview(segments)
        let hover = try #require(Hover.of(segments)), rest = style == .pane ? look.textSecondary : look.textTertiary, lit = style == .pane ? look.text : look.textSecondary
        let chosen = style == .pane ? look.text : look.menuHighlight.ink, bare = try Self.ground(segments, 1)
        #expect(segments.ink(1) == rest && segments.ink(0) == chosen)
        hover.mouseMoved(with: try Self.event(.mouseMoved, 1, segments))
        #expect(segments.pointed == 1 && segments.ink(1) == lit && segments.ink(0) == chosen, "\(style): the segment under the pointer is in \(segments.ink(1))")
        #expect(try Self.ground(segments, 1) == bare, "\(style): a segment under the pointer took a fill")
        segments.mouseDown(with: try Self.event(.leftMouseDown, 1, segments))
        #expect(segments.pressing == 1 && segments.ink(1) == lit)
        segments.mouseDragged(with: try Self.event(.leftMouseDragged, 0, segments))
        #expect(segments.pressing == nil, "\(style): dragged off, the press stayed")
        segments.mouseDragged(with: try Self.event(.leftMouseDragged, 1, segments))
        segments.mouseUp(with: try Self.event(.leftMouseUp, 1, segments))
        #expect(segments.pressing == nil && segments.chosen == "Chat")
        guard style == .pane else { return }
        hover.mouseMoved(with: try Self.event(.mouseMoved, 0, segments))
        segments.isEnabled = false
        #expect(segments.ink(0) == look.textTertiary, "a disabled control answers the pointer")
        hover.mouseExited(with: try Self.event(.mouseMoved, 0, segments))
        #expect(segments.pointed == nil)
    }

    /// The darkest ink `segments` draws over its track, as a brightness from 0 to 1: its rounded
    /// corners' clear pixels are no ink.
    static func darkest(_ segments: Segments<String>) throws -> Double {
        let image = try #require(segments.bitmapImageRepForCachingDisplay(in: segments.bounds))
        segments.cacheDisplay(in: segments.bounds, to: image)
        let inks = (0 ..< image.pixelsWide).flatMap { x in (0 ..< image.pixelsHigh).compactMap { y in image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) } }.filter { $0.alphaComponent > 0.99 }.map(\.brightnessComponent)
        return Double(inks.min() ?? 1)
    }

    /// Disabled, it says so: its words fainter than any it draws enabled.
    @Test func aDisabledControlDrawsItsWordsFaint() throws {
        let segments = Self.segments(), enabled = try Self.darkest(segments)
        segments.isEnabled = false
        let disabled = try Self.darkest(segments)
        #expect(disabled > enabled + 0.15, "enabled its darkest ink is \(enabled), disabled \(disabled)")
    }

    /// Turned off or on, it is drawn again: nothing else draws it again when only that changes.
    @Test func turnedOffOrOnItIsDrawnAgain() {
        let segments = Self.segments(), window = NSWindow(contentRect: segments.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView?.addSubview(segments)
        segments.display()
        segments.isEnabled = false
        #expect(segments.needsDisplay, "disabled, it was not drawn again")
        segments.display()
        segments.isEnabled = true
        #expect(segments.needsDisplay, "enabled again, it was not drawn again")
    }
}
