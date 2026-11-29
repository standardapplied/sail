import AppKit
@testable import SailControls
import SailLook
import Testing

/// The segmented control New session's Form, New project's Size and How you work share: equal
/// segments as wide as the longest word, mirrored right to left, a click choosing another while it
/// is enabled, its words faint while it is not.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SegmentsTests {
    static func segments() -> Segments<String> {
        let segments = Segments(["Terminal", "Chat"], chosen: "Terminal", step: .micro, height: 22, look: .light) { $0 }
        #expect(segments.fittingSize.height == 22, "before its frame it is \(segments.fittingSize.height) pt tall")
        segments.frame = NSRect(x: 0, y: 0, width: Double(segments.fittingSize.width), height: 22)
        return segments
    }

    static func click(_ segments: Segments<String>, _ index: Int) throws {
        let rect = segments.rects[index], window = NSWindow(contentRect: segments.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView?.addSubview(segments)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: segments.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        segments.mouseUp(with: event)
    }

    @Test func eachSegmentIsAsWideAsTheLongestWordAndMirrors() {
        let segments = Self.segments()
        let widest = ceil(Double(NSAttributedString(string: "Terminal", attributes: [.font: NSFont.systemFont(ofSize: Look.Step.micro.points, weight: .medium)]).size().width))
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

    /// A segment under the pointer takes a quiet button's hover fill and its words the ink, pressed
    /// its pressed fill; the chosen one keeps its thumb; disabled, none answers.
    @Test func aSegmentUnderThePointerAnswersIt() throws {
        let segments = Self.segments(), look = Look.light, window = NSWindow(contentRect: segments.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView?.addSubview(segments)
        func event(_ type: NSEvent.EventType, _ index: Int) throws -> NSEvent {
            let rect = segments.rects[index]
            return try #require(NSEvent.mouseEvent(
                with: type, location: segments.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
            ))
        }
        #expect(segments.paint(1).fill == nil && segments.paint(1).label == look.textSecondary)
        segments.mouseMoved(with: try event(.mouseMoved, 1))
        #expect(segments.pointed == 1 && segments.paint(1).fill == look.fillHover && segments.paint(1).label == look.text && segments.paint(0).fill == nil)
        segments.mouseDown(with: try event(.leftMouseDown, 1))
        #expect(segments.paint(1).fill == look.fillPressed)
        segments.mouseUp(with: try event(.leftMouseUp, 1))
        #expect(segments.pressing == nil && segments.chosen == "Chat")
        segments.mouseMoved(with: try event(.mouseMoved, 0))
        segments.isEnabled = false
        #expect(segments.paint(0).fill == nil && segments.paint(0).label == look.textSecondary, "a disabled control answers the pointer")
        segments.mouseExited(with: try event(.mouseMoved, 0))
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
