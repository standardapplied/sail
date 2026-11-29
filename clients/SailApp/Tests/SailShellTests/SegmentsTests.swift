import AppKit
@testable import SailControls
import SailLook
import Testing

/// The segmented control New session's Form and New project's Size share: equal segments as wide
/// as the longest word, mirrored right to left, a click choosing another while it is enabled.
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
}
