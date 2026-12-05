import AppKit
import ImageIO
import SailLook

/// An image's bytes as ImageIO reads them: its size and frames from its header alone, and any frame
/// decoded no larger than asked. Bytes are only ever decoded: nothing in them is run or fetched.
/// It answers nil for bytes ImageIO finds no image in (damaged, a kind this system lacks). ImageIO
/// calls a file cut short complete and decodes what is there of it, so whether the bytes are the
/// whole file is not asked here: ``ImageView/show(_:whole:fits:)`` is told by its caller.
public struct ImageSource: @unchecked Sendable {
    private let source: CGImageSource
    private let still: Int
    /// Its pixels as it stands upright.
    public let width: Int, height: Int
    /// How long each frame of an animated file stays, in seconds; empty for a still.
    public let delays: [Double]
    /// How many times an animated file plays; 0 for ever.
    public let loops: Int

    /// The dictionaries animated kinds keep their timing in: the delay as written, the delay ImageIO
    /// clamps, and the loop count.
    private nonisolated(unsafe) static let timings: [(dictionary: CFString, unclamped: CFString, delay: CFString, loops: CFString)] = [
        (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime, kCGImagePropertyGIFLoopCount),
        (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime, kCGImagePropertyAPNGLoopCount),
        (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime, kCGImagePropertyWebPLoopCount),
    ]

    /// The GIF convention, which every browser and ImageIO's own clamped delay keep: a frame whose
    /// file gives it under 11 ms stays 100 ms, since files written with a delay of 0 or 10 ms were
    /// made for players that could not go that fast. These are the format's numbers, not the app's
    /// motion, so they are named here and not in `Look.Timing`.
    static let shortestFrame = 0.011, frameWhenShorter = 0.1
    /// The most frames an animated file plays: each frame's delay is asked of the system before
    /// anything is drawn, so a file of more (64 MB hold millions) is shown as its still.
    package static let mostFrames = 10_000

    public init?(_ bytes: Data) {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0 else { return nil }
        let still = CGImageSourceGetPrimaryImageIndex(source), count = CGImageSourceGetCount(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, still, nil) as? [CFString: Any],
              let wide = properties[kCGImagePropertyPixelWidth] as? Int, let high = properties[kCGImagePropertyPixelHeight] as? Int, wide > 0, high > 0 else { return nil }
        let turned = (5 ... 8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        (width, height) = turned ? (high, wide) : (wide, high)
        self.source = source
        self.still = still
        let file = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        guard (2 ... Self.mostFrames).contains(count), let timing = Self.timings.first(where: { file[$0.dictionary] != nil }) else {
            (delays, loops) = ([], 1)
            return
        }
        loops = (file[timing.dictionary] as? [CFString: Any])?[timing.loops] as? Int ?? 1
        delays = (0 ..< count).map { index in
            let frame = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[timing.dictionary] as? [CFString: Any]
            let delay = frame?[timing.unclamped] as? Double ?? frame?[timing.delay] as? Double ?? 0
            return delay < Self.shortestFrame ? Self.frameWhenShorter : delay
        }
    }

    /// Frame `index` of an animated file, or the still, no more than `longerSide` pixels along its
    /// longer side and never more than its own: ImageIO scales as it decodes, so a large photo
    /// never costs its full bitmap. Nil when its pixels do not decode.
    public func frame(_ index: Int = 0, longerSide: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(longerSide, max(width, height))),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, delays.isEmpty ? still : index, options as CFDictionary)
    }

    /// The system's name for its kind ("public.png"): what a copy of it is put on the pasteboard as.
    package var type: String? {
        CGImageSourceGetType(source) as String?
    }

    /// The still as a PNG, no more than `longerSide` pixels along its longer side: what an app
    /// that reads no WebP, AVIF or HEIF pastes.
    package func png(longerSide: Int) -> Data? {
        let data = NSMutableData()
        guard let image = frame(longerSide: longerSide), let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// An image file drawn in a pane: centred on the pane's own ground, of which it paints none (a
/// see-through image shows the pane through it, no checker: the contract names none), fitted with room around it and never enlarged past
/// one image pixel a screen pixel until the person zooms. Decoded off the main thread at the pixels
/// shown, so a large photo costs neither a hang nor its bitmap; an animated file plays one frame at
/// a time by the file's own delays and loop count, and holds still under Reduce Motion.
///
/// Zoom is the View menu's Bigger, Smaller and Actual Size (⌘+ ⌘− ⌘0), the same items a terminal
/// answers for its text size: whichever holds the keys takes them. A pinch zooms too, and a zoomed
/// image scrolls both ways under the kit's quiet scrollers, shown as it is zoomed.
@MainActor
public final class ImageView: NSView {
    public enum Outcome: Equatable, Sendable {
        case drawn(width: Int, height: Int)
        /// No whole image decodes from the bytes.
        case undecodable
        /// It says it has more pixels than the caller draws: nothing was decoded.
        case tooManyPixels(width: Int, height: Int)
    }

    /// The most pixels ever decoded along an image's longer side, which is also as far as it zooms:
    /// a bitmap of at most 256 MB however large the file says it is.
    public static let mostDecoded = 8192
    /// The zooms ⌘+ and ⌘− step through, in screen pixels an image pixel: whole ratios, so a zoomed
    /// pixel is a sharp square.
    public static let stops: [Double] = [0.125, 0.25, 0.5, 1, 2, 4, 8]

    /// The look of its scrollers: all of it that is the app's and not the picture's.
    public var look: Look {
        get { scroll.look }
        set { scroll.look = newValue }
    }

    /// What became of the bytes last shown.
    public var onOutcome: @MainActor (Outcome) -> Void = { _ in }
    /// The zoom changed.
    public var onZoom: @MainActor () -> Void = {}
    /// It took the keys.
    public var onKeys: @MainActor () -> Void = {}
    /// Runs `work` after `seconds`, and answers what cancels it: the one clock frames advance by.
    package var after: @MainActor (Double, @escaping @MainActor () -> Void) -> () -> Void = { seconds, work in
        let timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(work) }
        return { timer.invalidate() }
    }

    private let scroll: QuietScrollView
    /// Whether the person asked for less motion: the app's one setting, unless a test gives the
    /// view its own.
    private let motion: Motion
    /// Where ⌘C puts the image.
    package var pasteboard = NSPasteboard.general
    private let sheet = NSView()
    private var bytes = Data()
    package private(set) var source: ImageSource?
    /// Each showing's number: an answer from an earlier one, or after ``clear()``, is dropped.
    private var showing = 0
    private var fitted = true
    /// The longer side of the bitmap on screen and of the one being decoded, in pixels.
    package private(set) var decoded = 0
    private var asked = 0
    /// The frame of an animated file on screen.
    package private(set) var playing = 0
    private var plays = 0
    private var cancelNext: () -> Void = {}
    /// Bytes being opened, frames being decoded and a copy's PNG being made off the main thread,
    /// counted for the tests.
    package private(set) var decodes = 0
    /// The check and opening of the bytes last given: cancelled when they are replaced or let go,
    /// so the check of a large file ends there and not at the file's end.
    private var opening: Task<Void, Never>?

    public init(look: Look, motion: Motion = .shared) {
        scroll = QuietScrollView(look: look, bothWays: true)
        self.motion = motion
        super.init(frame: .zero)
        wantsLayer = true
        sheet.wantsLayer = true
        sheet.layer?.contentsGravity = .resize
        sheet.layer?.minificationFilter = .trilinear
        let clip = CentredClip()
        clip.drawsBackground = false
        scroll.contentView = clip
        scroll.documentView = sheet
        scroll.allowsMagnification = true
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(pinched), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: motion)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override public var acceptsFirstResponder: Bool {
        true
    }

    override public func becomeFirstResponder() -> Bool {
        onKeys()
        return true
    }

    override public func mouseDown(with _: NSEvent) {
        window?.makeFirstResponder(self)
    }

    /// Never mirrored: a picture reads the same way in every language.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        get { .leftToRight }
        set {}
    }

    /// Draws `bytes` in place of what it shows, which stays until they are decoded. `whole` says
    /// whether they are a file to its end, asked off the main thread and before anything is decoded:
    /// a file cut short is never drawn in part. `fits` says whether an image of that many pixels is
    /// to be decoded at all. ``onOutcome`` answers.
    public func show(_ bytes: Data, whole: @escaping @Sendable () -> Bool, fits: @escaping @Sendable (_ width: Int, _ height: Int) -> Bool) {
        showing += 1
        cancelNext()
        let mine = showing
        decodes += 1
        opening?.cancel()
        opening = Task.detached(priority: .userInitiated) { [weak self] in
            let source = whole() ? ImageSource(bytes) : nil
            await self?.opened(source, bytes, fits, mine)
        }
    }

    /// Lets go of the image, its bytes and anything under way: the pane's tab closed, or its file
    /// is no image any more.
    public func clear() {
        showing += 1
        opening?.cancel()
        cancelNext()
        (source, bytes, decoded, asked, playing, plays, fitted) = (nil, Data(), 0, 0, 0, 0, true)
        sheet.layer?.contents = nil
    }

    private func opened(_ source: ImageSource?, _ bytes: Data, _ fits: (Int, Int) -> Bool, _ mine: Int) {
        decodes -= 1
        guard mine == showing else { return }
        guard let source else { return fail(.undecodable) }
        guard fits(source.width, source.height) else { return fail(.tooManyPixels(width: source.width, height: source.height)) }
        (self.source, self.bytes, decoded, asked, playing, plays, fitted) = (source, bytes, 0, 0, 0, 0, true)
        needsLayout = true
        layoutSubtreeIfNeeded()
        decode()
    }

    private func fail(_ outcome: Outcome) {
        clear()
        onOutcome(outcome)
    }

    /// The image at one screen pixel an image pixel, in points.
    private var own: NSSize {
        guard let source else { return .zero }
        let scale = Double(window?.backingScaleFactor ?? 1)
        return NSSize(width: Double(source.width) / scale, height: Double(source.height) / scale)
    }

    /// The magnification that fits it in the pane with room around it, never over one.
    package var fit: Double {
        let own = own, room = Look.Space.l
        guard own.width > 0, own.height > 0 else { return 1 }
        let fit = min(1, (Double(bounds.width) - 2 * room) / Double(own.width), (Double(bounds.height) - 2 * room) / Double(own.height))
        return max(fit, 1 / Double(max(own.width, own.height)))
    }

    /// As far as it zooms: eight screen pixels an image pixel, or less for an image whose longer
    /// side would then be decoded past ``mostDecoded``; never under the fit.
    private var most: Double {
        guard let source else { return 1 }
        return max(fit, min(Self.stops[Self.stops.count - 1], Double(Self.mostDecoded) / Double(max(source.width, source.height))))
    }

    /// The zoom in screen pixels an image pixel.
    package var zoom: Double {
        Double(scroll.magnification)
    }

    /// The zoom in percent of the image's own pixels while the person has zoomed; nil at the fit.
    public var percent: Int? {
        fitted || source == nil ? nil : Int((zoom * 100).rounded())
    }

    /// The image's frame in the pane, in points: for the tests and the drive.
    package var shown: NSRect {
        convert(sheet.bounds, from: sheet)
    }

    /// The scroll view it pans in, for the tests.
    package var scrolls: QuietScrollView {
        scroll
    }

    /// The bitmap on screen, for the tests: gone once the view lets go.
    package var bitmap: AnyObject? {
        sheet.layer?.contents as AnyObject?
    }

    package var isDrawn: Bool {
        sheet.layer?.contents != nil
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        scroll.frame = bounds
        guard source != nil else { return }
        if sheet.frame.size != own { sheet.setFrameSize(own) }
        scroll.minMagnification = fit
        scroll.maxMagnification = most
        if fitted, zoom != fit { scroll.magnification = fit }
        sharpen()
        decode()
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    /// Past its own pixels each is drawn as a square; under them, smoothed.
    private func sharpen() {
        sheet.layer?.magnificationFilter = zoom > 1 ? .nearest : .linear
    }

    @objc public func increaseFontSize(_: Any?) {
        guard let next = Self.stops.first(where: { $0 > zoom * 1.001 && $0 <= most * 1.001 }) else { return }
        zoom(to: next)
    }

    @objc public func decreaseFontSize(_: Any?) {
        zoom(to: Self.stops.last { $0 < zoom / 1.001 && $0 > fit } ?? fit)
    }

    @objc public func resetFontSize(_: Any?) {
        zoom(to: fit)
    }

    private func zoom(to next: Double) {
        guard source != nil else { return }
        let visible = sheet.visibleRect
        scroll.setMagnification(next, centeredAt: NSPoint(x: visible.midX, y: visible.midY))
        zoomed()
    }

    @objc private func pinched() {
        zoomed()
    }

    private func zoomed() {
        fitted = zoom <= fit * 1.001
        sharpen()
        decode()
        scroll.flashScrollers()
        onZoom()
    }

    /// The file's own bytes under its kind at once and, for every app that reads no such file, a
    /// PNG of the image beside them once it is made; a PNG is both already. The PNG of a large
    /// photo takes seconds to make, and a promise kept when an app pastes is kept on the main
    /// thread: so it is made here, off it, and left out when something else was copied meanwhile.
    @objc public func copy(_: Any?) {
        guard let source, let type = source.type else { return }
        let bytes = bytes, side = Self.mostDecoded, copied = write([(type, bytes)])
        guard type != NSPasteboard.PasteboardType.png.rawValue else { return }
        decodes += 1
        Task.detached(priority: .userInitiated) { [weak self] in
            let png = source.png(longerSide: side)
            await self?.made(png, beside: bytes, as: type, copied)
        }
    }

    private func made(_ png: Data?, beside bytes: Data, as type: String, _ copied: Int) {
        decodes -= 1
        guard let png, pasteboard.changeCount == copied else { return }
        write([(type, bytes), (NSPasteboard.PasteboardType.png.rawValue, png)])
    }

    /// One item of `kinds`, each the system's name for a kind and its bytes, in place of what the
    /// pasteboard held; its change count after.
    @discardableResult private func write(_ kinds: [(String, Data)]) -> Int {
        let item = NSPasteboardItem()
        for (type, data) in kinds { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }

    /// The pixels its longer side takes on screen now, no more than its own or ``mostDecoded``; none
    /// before the pane first gives it room, where the fit is a pixel: bytes that open before that
    /// layout would be decoded at a pixel, drawn so, and decoded again once it has room.
    private var needed: Int {
        guard let source, !bounds.isEmpty else { return 0 }
        let longer = Double(max(source.width, source.height))
        return Int(min(longer, Double(Self.mostDecoded), (longer * zoom).rounded(.up)))
    }

    /// Decodes the frame shown at the pixels now needed, unless a bitmap that large is here or coming.
    private func decode() {
        guard let source, needed > max(decoded, asked) else { return }
        asked = needed
        decode(source, playing, longerSide: needed) { [weak self] image, side in
            guard let self else { return }
            guard let image else { return fail(.undecodable) }
            let first = decoded == 0
            (decoded, asked) = (side, 0)
            sheet.layer?.contents = image
            if first {
                onOutcome(.drawn(width: source.width, height: source.height))
                play()
            }
            decode()
        }
    }

    private func decode(_ source: ImageSource, _ index: Int, longerSide: Int, then: @escaping @MainActor (CGImage?, Int) -> Void) {
        let mine = showing
        decodes += 1
        Task.detached(priority: .userInitiated) { [weak self] in
            let image = source.frame(index, longerSide: longerSide)
            await self?.decoded(image, longerSide, mine, then)
        }
    }

    private func decoded(_ image: sending CGImage?, _ side: Int, _ mine: Int, _ then: @MainActor (CGImage?, Int) -> Void) {
        decodes -= 1
        guard mine == showing else { return }
        then(image, side)
    }

    /// The next frame of an animated file once this one's time is up, decoded as it is needed, so
    /// two frames at most are held; the last frame stays when the file's plays are done. Only
    /// while it can be seen: in a window, and neither it nor a view it is in hidden, as the pane
    /// of a tab behind another is.
    private func play() {
        cancelNext()
        guard let source, source.delays.count > 1, !motion.reduced, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        let last = playing == source.delays.count - 1
        guard !last || source.loops == 0 || plays + 1 < source.loops else { return }
        cancelNext = after(source.delays[playing]) { [weak self] in
            guard let self, self.source != nil else { return }
            let next = last ? 0 : playing + 1
            decode(source, next, longerSide: max(decoded, 1)) { [weak self] image, _ in
                guard let self, let image else { return }
                if last { plays += 1 }
                playing = next
                sheet.layer?.contents = image
                play()
            }
        }
    }

    @objc private func motionChanged() {
        play()
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        play()
    }

    override public func viewDidHide() {
        super.viewDidHide()
        play()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        play()
    }
}

/// A clip that centres a document smaller than itself, on whole screen pixels so a fitted image is
/// never drawn between two.
private final class CentredClip: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let document = documentView, rect.width > 0 else { return rect }
        let pixels = Double(frame.width / rect.width) * Double(window?.backingScaleFactor ?? 1)
        if rect.width > document.frame.width { rect.origin.x = (Double(document.frame.width - rect.width) / 2 * pixels).rounded() / pixels }
        if rect.height > document.frame.height { rect.origin.y = (Double(document.frame.height - rect.height) / 2 * pixels).rounded() / pixels }
        return rect
    }
}
