import AppKit
import Foundation
import SailControls
import SailLook
import SailPanels
import SailSession
@testable import SailShell
import SailTestPasskey
import SailVT
import Testing

/// What the shell's suites share: a shell never shown, defaults of a test's own, a wait on the main queue, a control pressed and
/// a field typed in as a person would with none of AppKit's own tracking, and where a view draws ink.
@MainActor
enum Support {
    /// Whether `condition` holds before a wait of two bounds ends, asked again after each turn of the main queue. `seconds` is the
    /// wait's own: every suite's tests share the main actor, and a turn the main queue took longer than ``slice`` to come round to
    /// was spent in other tests' work, so it counts as one slice, and load alone does not fail a wait. A wait that had one turn in
    /// five seconds was once judged as if it had waited five (a sheet's close, two hops of the main queue away, read as never
    /// coming). `ceiling` is the clock's, whoever the turns were spent on: what never comes is not waited for past it.
    static func until(_ seconds: Double = 5, ceiling: Duration = ceiling, _ condition: () -> Bool) async -> Bool {
        var left = Duration.seconds(seconds)
        let end = ContinuousClock.now + ceiling
        while !condition() {
            guard left > .zero, ContinuousClock.now < end else { return false }
            let began = ContinuousClock.now
            await turn()
            left -= min(ContinuousClock.now - began, slice)
        }
        return true
    }

    /// The most of one turn of the main queue that a wait counts as its own.
    static let slice = Duration.milliseconds(100)

    /// The longest any wait lasts by the clock, far past what a loaded machine takes to give a wait its own seconds.
    static let ceiling = Duration.seconds(60)

    /// Returns once every block already on the main queue has run, main actor jobs among them.
    static func turn() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
    }

    /// A wait no clock ends: only a ring, which cancels it, does.
    static let unending: @Sendable (Duration) async throws -> Void = { _ in
        let never = AsyncStream<Void> { _ in }
        for await _ in never {}
    }

    /// The app's shell in `look`, never shown, its passkeys a software one and its defaults the test's own.
    static func shell(_ look: Look, defaults: UserDefaults? = nil) throws -> ShellApp {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-tabs-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let passkey = SoftwarePasskey(file: folder.appending(path: "passkey.json"))
        return try ShellApp(fonts: LookTests.fonts, helper: nil, look: look, passkeys: { _ in passkey }, defaults: defaults ?? Self.defaults())
    }

    /// `shell`'s windows brought forward and put away by no one but the count kept: a test orders none in, and says what shows. What it
    /// brought forward, in order: true for Settings, false for the main window.
    @discardableResult
    static func unshown(_ shell: ShellApp) -> Brought {
        let brought = Brought()
        shell.shown = { _ in true }
        shell.bringForward = { _ in brought.came(settings: false) }
        shell.settings.bringForward = { _ in brought.came(settings: true) }
        shell.settings.putAway = { _ in brought.wentAway() }
        shell.settings.isKey = { _ in brought.settingsKey }
        return brought
    }

    final class Brought {
        private(set) var windows: [Bool] = []
        /// Settings holds the keys: the last one brought forward, and not put away since.
        private(set) var settingsKey = false

        func came(settings: Bool) {
            windows.append(settings)
            settingsKey = settings
        }

        func wentAway() {
            settingsKey = false
        }
    }

    /// Defaults of a test's own, so no suite running beside it reads or overwrites what it keeps.
    static func defaults() -> UserDefaults {
        let name = "sail.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// `button` pressed as a click presses it, an enabled button's action sent, with none of AppKit's
    /// own click handling (`performClick`, a mouse-down's tracking). That asks AppKit for the next
    /// event, which starts its event thread pulling the window server's events, and from then on each
    /// one it pulls signals the main thread by stopping the main run loop: with no `NSApp.run` under a
    /// test, that ends Swift's asynchronous `main` and the suite's process mid-run (#499).
    static func press(_ button: NSButton) {
        guard button.isEnabled else { return }
        _ = button.sendAction(button.action, to: button.target)
    }

    /// `text` typed into `field`, its delegate told as the field tells it.
    static func type(_ text: String, into field: SailTextField) {
        field.field.stringValue = text
        field.field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field.field))
    }

    /// `view` clicked at its middle as a mouse-up there tells it, with none of AppKit's own tracking.
    static func click(_ view: NSView) throws {
        let window = try #require(view.window)
        let at = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        view.mouseUp(with: up)
    }

    /// The columns, in points, where `view` draws ink inside `band` on the ground at the band's
    /// corner, as it draws itself now, drawn at 4 pixels a point whatever the screen's scale: a 1x
    /// screen (CI's) would round every edge to a whole point and the 2x Macs to half of one.
    static func ink(in view: NSView, _ band: NSRect) throws -> ClosedRange<Double>? {
        view.layoutSubtreeIfNeeded()
        let scale = 4.0
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((Double(view.bounds.width) * scale).rounded(.up)), pixelsHigh: Int((Double(view.bounds.height) * scale).rounded(.up)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let rows = max(0, Int(Double(band.minY) * scale)) ..< min(bitmap.pixelsHigh, Int(Double(band.maxY) * scale))
        let xs = max(0, Int(Double(band.minX) * scale)) ..< min(bitmap.pixelsWide, Int(Double(band.maxX) * scale))
        let ground = try #require(bitmap.colorAt(x: xs.lowerBound, y: rows.lowerBound)?.usingColorSpace(.sRGB))
        let columns = xs.filter { x in
            rows.contains { y in
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return abs(pixel.redComponent - ground.redComponent) + abs(pixel.greenComponent - ground.greenComponent) + abs(pixel.blueComponent - ground.blueComponent) + abs(pixel.alphaComponent - ground.alphaComponent) > 0.3
            }
        }
        guard let first = columns.first, let last = columns.last else { return nil }
        return Double(first) / scale ... Double(last + 1) / scale
    }

    /// Where the first ink of `bitmap` (drawn at `scale`) starts in `band`'s rows, from `from` points
    /// on, in pixels to a fraction: each row's first inked pixel less the share of it its ink
    /// covers, the least of the rows.
    static func inkStart(_ bitmap: NSBitmapImageRep, rows band: NSRect, from: Double, scale: Double) -> Double? {
        func channels(_ x: Int, _ y: Int) -> [Double] {
            Self.channels(bitmap.colorAt(x: x, y: y))
        }
        let start = Int(from * scale), end = Int(Double(band.midX) * scale)
        var least: Double?
        for y in Int(Double(band.minY) * scale) ..< Int(Double(band.maxY) * scale) {
            let ground = channels(start, y)
            let away: [Double] = (start ..< end).map { distance(channels($0, y), ground) }
            guard let most = away.max(), most > 0.3, let first = away.firstIndex(where: { $0 > 0.02 }) else { continue }
            least = min(least ?? .infinity, Double(start + first) + 1 - min(1, away[first] / most))
        }
        return least
    }

    /// `view` as it draws itself now, at `scale` pixels a point.
    static func drawn(_ view: NSView, scale: Double) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    /// Each of `found`'s channels within `within` of `wanted`'s.
    static func near(_ found: RGB, _ wanted: RGB, within: Int = 3) -> Bool {
        abs(Int(found.red) - Int(wanted.red)) <= within && abs(Int(found.green) - Int(wanted.green)) <= within && abs(Int(found.blue) - Int(wanted.blue)) <= within
    }

    /// A key down of `code`, typing `characters` with `modifiers` held.
    static func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    /// A mouse event of `type` at `point` in `view`, as the window server sends it.
    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0
        ))
    }

    static func returnKey() throws -> NSEvent {
        try key(36, "\r")
    }

    static func escape() throws -> NSEvent {
        try key(53, "\u{1b}")
    }

    /// The item of `menu` titled `title` chosen, as the menu chooses it.
    static func pick(_ title: String, in menu: NSMenu?) throws {
        let menu = try #require(menu, "no menu")
        let index = try #require(menu.items.firstIndex { $0.title == title }, "the menu offers \(menu.items.map(\.title)), not \(title)")
        menu.performActionForItem(at: index)
    }

    /// Every view of kind `kind` in `view`, itself first, in the order its subviews stand.
    static func found<Found: NSView>(_ kind: Found.Type, in view: NSView) -> [Found] {
        if let view = view as? Found { return [view] }
        return view.subviews.flatMap { Self.found(kind, in: $0) }
    }

    /// The light look's colours that the dark look does not share, under any of its tokens: any of them left on a view after the
    /// change is a view that kept the light look (light `onInverse` is dark `text`, which a view rightly drawn dark draws).
    static let lightOnly: [NSColor] = {
        let dark = Dictionary(uniqueKeysWithValues: Mirror(reflecting: Look.dark).children.compactMap { child in child.label.map { ($0, child.value) } })
        let darkTints = dark.values.compactMap { Self.tint($0) }
        return Mirror(reflecting: Look.light).children.compactMap { child -> NSColor? in
            guard let label = child.label, let light = Self.tint(child.value), let other = dark[label].flatMap({ Self.tint($0) }), light != other, !darkTints.contains(light) else { return nil }
            return NSColor(light)
        }
    }()

    /// A colour token's tint: a tint, or an sRGB colour (the type a tint is made of) at full opacity.
    nonisolated static func tint(_ value: Any) -> Tint? {
        func cast<Wanted>(_ value: Any, like _: Wanted) -> Wanted? {
            value as? Wanted
        }
        return (value as? Tint) ?? cast(value, like: Tint(0).rgb).map { Tint($0) }
    }

    /// Everything `view` shows that still carries the light look: under it, and in its window's
    /// attached sheet and child windows (a tooltip up), each of which floats over it.
    static func keptLightAnywhere(_ view: NSView) -> [String] {
        let floating = ([view.window?.attachedSheet].compactMap { $0 } + (view.window?.childWindows ?? [])).compactMap(\.contentView)
        return keptLight(under: view) + floating.flatMap { keptLight(under: $0).map { "a floating window: \($0)" } }
    }

    /// Every view shown under `root` that still carries the light look: a stored look that is not
    /// the dark one (anywhere in its class chain), words in a light-only colour, or a light ground.
    static func keptLight(under root: NSView) -> [String] {
        var kept: [String] = []
        func walk(_ view: NSView) {
            guard !view.isHidden else { return }
            var mirror: Mirror? = Mirror(reflecting: view)
            while let current = mirror {
                for child in current.children where (child.value as? Look).map({ $0 != .dark }) == true {
                    kept.append("\(Swift.type(of: view)).\(child.label ?? "look")")
                }
                mirror = current.superclassMirror
            }
            if let label = view as? NSTextField {
                let words = label.attributedStringValue
                var colours = [label.textColor].compactMap { $0 }
                words.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: words.length)) { value, _, _ in
                    if let colour = value as? NSColor { colours.append(colour) }
                }
                if !words.string.isEmpty, colours.contains(where: { colour in Self.lightOnly.contains(colour) }) {
                    kept.append("the words \"\(words.string.prefix(24))\"")
                }
            }
            if let ground = view.layer?.backgroundColor, Self.lightOnly.contains(where: { $0.cgColor == ground }) {
                kept.append("\(Swift.type(of: view))'s ground")
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        walk(root)
        return kept
    }

    /// How far apart two colours' channels are, summed.
    static func distance(_ one: [Double], _ other: [Double]) -> Double {
        zip(one, other).map { abs($0 - $1) }.reduce(0, +)
    }

    /// `colour`'s sRGB red, green, blue and alpha; none, clear.
    static func channels(_ colour: NSColor?) -> [Double] {
        guard let colour = colour?.usingColorSpace(.sRGB) else { return [0, 0, 0, 0] }
        return [Double(colour.redComponent), Double(colour.greenComponent), Double(colour.blueComponent), Double(colour.alphaComponent)]
    }
}

/// Measured geometry agrees within half a point: never compared exactly, as layout and conversions
/// round.
func near(_ a: CGFloat, _ b: CGFloat) -> Bool {
    abs(a - b) < 0.5
}

func near(_ a: NSPoint, _ b: NSPoint) -> Bool {
    near(a.x, b.x) && near(a.y, b.y)
}

func near(_ a: NSRect, _ b: NSRect) -> Bool {
    near(a.origin, b.origin) && near(a.width, b.width) && near(a.height, b.height)
}

/// A window that says it is key, as the person's front window is (a test process's own windows
/// cannot be made key), until a sheet over it or another window (`key` false) takes key status, as
/// AppKit hands it to a sheet; each change told as AppKit tells it.
final class KeyWindow: NSWindow {
    private var sheetsOver: Set<ObjectIdentifier> = []
    /// A sheet began over it, once AppKit has it and the window has been told.
    var onSheet: () -> Void = {}
    /// A responder asked to take the keys, once asked: a test does there what AppKit may do then.
    var onFirstResponder: (NSResponder?) -> Void = { _ in }

    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let made = super.makeFirstResponder(responder)
        onFirstResponder(responder)
        return made
    }

    var key = true {
        didSet { told(wasKey: oldValue && sheetsOver.isEmpty) }
    }

    override var isKeyWindow: Bool {
        key && sheetsOver.isEmpty
    }

    override func beginSheet(_ sheet: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        let was = isKeyWindow
        sheetsOver.insert(ObjectIdentifier(sheet))
        super.beginSheet(sheet, completionHandler: handler)
        told(wasKey: was)
        onSheet()
    }

    override func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
        let was = isKeyWindow
        sheetsOver.remove(ObjectIdentifier(sheet))
        super.endSheet(sheet, returnCode: returnCode)
        told(wasKey: was)
    }

    override func endSheet(_ sheet: NSWindow) {
        let was = isKeyWindow
        sheetsOver.remove(ObjectIdentifier(sheet))
        super.endSheet(sheet)
        told(wasKey: was)
    }

    private func told(wasKey: Bool) {
        guard isKeyWindow != wasKey else { return }
        NotificationCenter.default.post(name: isKeyWindow ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self)
    }
}

extension ChannelsPanelModel {
    /// The facts of the thread row `id` Home's side panel shows.
    func facts(_ id: String) -> ThreadRowFacts? {
        lines.lazy.compactMap { line -> ThreadRowFacts? in if case let .thread(facts, _) = line, facts.id == id { facts } else { nil } }.first
    }
}
