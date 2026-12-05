import AppKit
import ImageIO
import SailControls
import SailFiles
import SailLook
import Synchronization
import Testing

/// The image view and the decoder under it (the spec `sail-app-shows-an-image-file`). Every fixture
/// is made here: by ImageIO's own encoders, or as bytes for the one kind macOS decodes but does not
/// encode (WebP).
@MainActor @Suite struct ImageViewTests {
    /// The kinds a file pane draws, by the system's name for each.
    static let kinds = ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp", "public.avif", "public.heic", "public.tiff", "com.microsoft.bmp", "com.microsoft.ico"]

    /// The smallest lossless WebP: one pixel.
    static let webp: [UInt8] = [
        0x52, 0x49, 0x46, 0x46, 0x1A, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4C, 0x0D, 0x00, 0x00, 0x00, 0x2F, 0x00, 0x00, 0x00, 0x10, 0x07, 0x10, 0x11, 0x11, 0x88, 0x88, 0xFE, 0x07, 0x00,
    ]

    /// A `width` by `height` picture, its left half one ink and its right half another, see-through
    /// when `clear`.
    static func picture(_ width: Int, _ height: Int, clear: Bool = false, ink: CGFloat = 0.8) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: ink, green: 0.2, blue: 0.1, alpha: clear ? 0.5 : 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0.1, green: 0.3, blue: ink, alpha: clear ? 0 : 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try #require(context.makeImage())
    }

    /// `frames` written as one file of `type`, nil where this macOS has no encoder for it.
    static func file(_ type: String, _ frames: [CGImage], delays: [Double] = [], loops: Int = 0) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, frames.count, nil) else { return nil }
        if !delays.isEmpty { CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loops]] as CFDictionary) }
        for (index, frame) in frames.enumerated() {
            let timing = delays.isEmpty ? nil : [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delays[index]]] as CFDictionary
            CGImageDestinationAddImage(destination, frame, timing)
        }
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func png(_ width: Int, _ height: Int, clear: Bool = false) throws -> Data {
        try #require(file("public.png", [try picture(width, height, clear: clear)]))
    }

    /// Turns of the main queue until nothing is being decoded and no answer is on its way.
    static func settled(_ view: ImageView) async {
        repeat {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        } while view.decodes > 0
    }

    final class Seen {
        var outcomes: [ImageView.Outcome] = []
        var due: [(seconds: Double, work: @MainActor () -> Void)] = []
        var cancelled = 0
    }

    static func view(_ width: Double = 200, _ height: Double = 200, motion: Motion = Motion(reduced: false)) -> (ImageView, Seen) {
        let view = ImageView(look: .light, motion: motion), seen = Seen()
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.onOutcome = { seen.outcomes.append($0) }
        view.after = { seconds, work in
            seen.due.append((seconds, work))
            return { seen.cancelled += 1 }
        }
        return (view, seen)
    }

    static func shown(_ bytes: Data, in size: (Double, Double) = (200, 200), motion: Motion = Motion(reduced: false), fits: @escaping @Sendable (Int, Int) -> Bool = { _, _ in true }) async -> (ImageView, Seen) {
        let (view, seen) = view(size.0, size.1, motion: motion)
        view.show(bytes, whole: { true }, fits: fits)
        await settled(view)
        return (view, seen)
    }

    /// A window that is never on screen, `view` in it: an animated file plays only in one.
    static func window(holding view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    /// A GIF of `frames` frames of one pixel, 50 ms each, written by hand: thousands of them are
    /// 23 bytes each here, and long work for ImageIO's encoder.
    static func gif(frames: Int) -> Data {
        let head: [UInt8] = Array("GIF89a".utf8) + [1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255]
        let frame: [UInt8] = [0x21, 0xF9, 4, 0, 5, 0, 0, 0, 0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 1, 0]
        return Data(head + [[UInt8]](repeating: frame, count: frames).joined() + [0x3B])
    }

    /// A 16 × 12 AVIF and HEIC, each written by ImageIO on macOS 26 from ``picture(_:_:clear:ink:)``
    /// for these tests: a Mac with no encoder for a kind (CI's has no HEVC hardware) decodes these.
    static let fixtures: [String: Data] = [
        "org.webmproject.webp": Data(webp),
        "public.avif": Data(base64Encoded: "AAAAIGZ0eXBhdmlmAAAAAE1pUHJhdmlmbWlhZm1pZjEAAAEhbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAAAOcGl0bQAAAAAAAQAAACNpaW5mAAAAAAABAAAAFWluZmUCAAAAAAEAAGF2MDEAAAAAgWlwcnAAAABgaXBjbwAAABNjb2xybmNseAACAAIABoAAAAAMY2xsaQDLAEAAAAAUaXNwZQAAAAAAAAAQAAAADAAAAAlpcm90AAAAABBwaXhpAAAAAAMICAgAAAAMYXYxQ4EADAAAAAAZaXBtYQAAAAAAAAABAAEGgQIDBYaEAAAAHmlsb2MAAAAARAAAAQABAAAAAQAAAVEAAAA0AAAAAW1kYXQAAAAAAAAARBIACg0AAAABn9n/8CBAQNCAMiEUAGSAAgggiL/OevCYlJmJRycL774XgzTk0t1yh/QO0SA=")!,
        "public.heic": Data(base64Encoded: "AAAAJGZ0eXBoZWljAAAAAG1pZjFNaVBybWlhZk1pSEJoZWljAAABhm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAHBpY3QAAAAAAAAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAADnBpdG0AAAAAAAEAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABodmMxAAAAAOZpcHJwAAAAxWlwY28AAAATY29scm5jbHgAAgACAAaAAAAADGNsbGkAywBAAAAAFGlzcGUAAAAAAAAAEAAAAAwAAAAJaXJvdAAAAAAQcGl4aQAAAAADCAgIAAAAcWh2Y0MBA3AAAACwAAAAAAAe8AD8/fj4AAALA6AAAQAXQAEMAf//A3AAAAMAsAAAAwAAAwAecCShAAEAI0IBAQNwAAADALAAAAMAAAMAHqAUIEHAkw3iHuRZVNwICBgCogABAAlEAcBhcshEU2QAAAAZaXBtYQAAAAAAAAABAAEGgQIDBYaEAAAAHmlsb2MAAAAARAAAAQABAAAAAQAAAboAAABGAAAAAW1kYXQAAAAAAAAAVgAAAEIoAa+jVRpevf8tv/0vsrZ/W/claZTg+8qF65N7///Klhh73/7Qn//jvbvw85emdWM8WLEz/8XlH0dJ+UXyvYm7wzA=")!,
    ]

    /// A file of every kind the pane draws, with its pixels: written here by this Mac's encoder
    /// where it has one that writes (40 × 30; an ICO is square), and the fixture where it has none,
    /// or both. `made` names the kinds this Mac wrote.
    static func files() throws -> (files: [(kind: String, bytes: Data, width: Int, height: Int)], made: [String]) {
        var files: [(kind: String, bytes: Data, width: Int, height: Int)] = [], made: [String] = []
        for kind in kinds {
            let (width, height) = kind == "com.microsoft.ico" ? (32, 32) : (40, 30)
            if let written = file(kind, [try picture(width, height)]) {
                files.append((kind, written, width, height))
                made.append(kind)
            }
            if let fixture = fixtures[kind] { files.append((kind, fixture, kind == "org.webmproject.webp" ? 1 : 16, kind == "org.webmproject.webp" ? 1 : 12)) }
        }
        return (files, made)
    }

    /// What this macOS can show, said plainly and never passed over: ImageIO names a decoder for
    /// every kind the pane draws on every macOS the app runs on (15 and later: CI's and the build
    /// Macs'), and a real file of every kind is decoded at its own pixels, scaled as it is decoded
    /// and never enlarged. A Mac that lacked one would turn this red, and its pane would say the
    /// sentence (`FilePaneTests.anImageThatIsCutOrCannotBeDrawnIsTheSentence`), never stay blank.
    @Test func everyKindIsDecodedByThisMac() throws {
        let decoders = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
        #expect(Set(Self.kinds).subtracting(decoders).isEmpty, "this macOS decodes no \(Set(Self.kinds).subtracting(decoders).sorted())")
        let (files, made) = try Self.files()
        for (kind, bytes, width, height) in files {
            let source = try #require(ImageSource(bytes), "\(kind) was not decoded")
            #expect(source.width == width && source.height == height && source.delays.isEmpty, "\(kind) read as \(source.width) × \(source.height)")
            let half = max(1, max(width, height) / 2)
            let small = try #require(source.frame(longerSide: half), "\(kind) decoded no pixels")
            #expect(max(small.width, small.height) == half && abs(small.height * width - small.width * height) <= width, "\(kind) was decoded at \(small.width) × \(small.height), not scaled to \(half) along its longer side")
            #expect(source.frame(longerSide: 4000)?.width == width, "\(kind) was enlarged past its own pixels")
        }
        print("ImageViewTests: macOS \(ProcessInfo.processInfo.operatingSystemVersionString) decoded \(Set(files.map(\.kind)).sorted()); it wrote \(made.sorted()), and has no encoder that writes \(Set(Self.kinds).subtracting(made).sorted())")
        #expect(Set(files.map(\.kind)) == Set(Self.kinds), "no file of \(Set(Self.kinds).subtracting(files.map(\.kind)).sorted()) was made or kept here")
        #expect(Set(["public.png", "public.jpeg", "com.compuserve.gif", "public.tiff", "com.microsoft.bmp", "com.microsoft.ico"]).isSubset(of: made), "a kind every macOS writes was not written")
    }

    /// A file cut short is never a picture, in whole or in part. ImageIO calls a cut file complete
    /// and decodes what is there, so every cut of a real file of every kind (and of an animated
    /// GIF, which it would play with fewer frames) is either not whole by its format's own lengths
    /// or not decoded: the two questions the view asks before it draws.
    @Test func noCutOfAnyKindIsDrawn() throws {
        let frames = try [0.2, 0.5, 0.9].map { try Self.picture(32, 32, ink: $0) }
        let animated = try #require(Self.file("com.compuserve.gif", frames, delays: [0.1, 0.1, 0.1]))
        var drawnByImageIO = 0
        for (name, whole, _, _) in try Self.files().files + [("com.compuserve.gif", animated, 32, 32)] {
            let kind = try #require(ImageKind.of(whole), "\(name) is no kind by its bytes")
            #expect(kind.holdsWhole(Array(whole)) && ImageSource(whole) != nil, "a whole \(name) was refused")
            let cuts = Set(Array(stride(from: 0, to: whole.count, by: max(1, whole.count / 257))) + Array(max(0, whole.count - 24) ..< whole.count))
            for length in cuts.sorted() {
                let cut = whole.prefix(length), decoded = ImageSource(cut)?.frame(longerSide: 64) != nil
                drawnByImageIO += decoded ? 1 : 0
                #expect(!(kind.holdsWhole(Array(cut)) && decoded), "\(name) cut to \(length) of \(whole.count) bytes would be drawn")
            }
        }
        #expect(drawnByImageIO > 0, "ImageIO drew no cut file here: the whole-file check is then untested by this suite")
    }

    /// Bytes that only begin as an image decode to nothing and crash nothing: a header that says
    /// 60,000 × 60,000 with no pixels after it, a signature alone, noise after a signature, nothing.
    /// And bytes the caller says are not whole are never opened at all.
    @Test func lyingBytesAreNoImage() async throws {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let huge: [UInt8] = signature + [0, 0, 0, 0x0D] + Array("IHDR".utf8) + [0, 0, 0xEA, 0x60, 0, 0, 0xEA, 0x60, 8, 6, 0, 0, 0] + [0x1D, 0x8B, 0x5A, 0x0C]
        var noise = SystemRandomNumberGenerator()
        let lying: [[UInt8]] = [[], signature, huge, Array("GIF89a".utf8) + (0 ..< 400).map { _ in UInt8.random(in: 0 ... 255, using: &noise) }, [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0xFF, count: 5000)]
        for bytes in lying {
            #expect(ImageSource(Data(bytes))?.frame(longerSide: 64) == nil, "\(bytes.count) lying bytes were drawn")
        }
        let (view, seen) = Self.view()
        view.show(try Self.png(40, 30), whole: { false }, fits: { _, _ in true })
        await Self.settled(view)
        #expect(seen.outcomes == [.undecodable] && !view.isDrawn && view.source == nil, "bytes said not to be whole were opened: \(seen.outcomes)")
    }

    @Test func anAnimatedFileSaysItsFramesTheirDelaysAndItsLoops() throws {
        let frames = try [0.2, 0.5, 0.9].map { try Self.picture(8, 8, ink: $0) }
        let endless = try #require(Self.file("com.compuserve.gif", frames, delays: [0.05, 0.2, 0], loops: 0)), two = try #require(Self.file("com.compuserve.gif", frames, delays: [0.05, 0.05, 0.05], loops: 2))
        let forever = try #require(ImageSource(endless))
        #expect(forever.delays == [0.05, 0.2, 0.1] && forever.loops == 0, "delays \(forever.delays), loops \(forever.loops)")
        let twice = try #require(ImageSource(two))
        #expect(twice.loops == 2 && twice.frame(2, longerSide: 8) != nil)
    }

    /// A file of more frames than are played (10,000) is shown as its still, and says nothing of
    /// it: no delay of its frames is asked for.
    @Test func aFileOfMoreFramesThanArePlayedIsItsStill() throws {
        let most = try #require(ImageSource(Self.gif(frames: ImageSource.mostFrames)), "ImageIO read no hand-written GIF")
        #expect(most.delays == [Double](repeating: 0.05, count: 10_000) && most.width == 1 && most.height == 1, "\(most.delays.count) frames, the first \(most.delays.prefix(2))")
        let over = try #require(ImageSource(Self.gif(frames: ImageSource.mostFrames + 1)))
        #expect(over.delays.isEmpty && over.frame(longerSide: 1) != nil, "a file of 10,001 frames says \(over.delays.count) delays")
    }

    /// Fitted with 16 pt around it and centred; never enlarged at the fit; drawn at the pixels shown.
    @Test func itFitsCentredAndIsNeverEnlarged() async throws {
        let (wide, seen) = await Self.shown(try Self.png(400, 200))
        #expect(seen.outcomes == [.drawn(width: 400, height: 200)] && wide.isDrawn)
        #expect(abs(wide.fit - 168.0 / 400) < 0.0001 && abs(wide.zoom - wide.fit) < 0.0001 && wide.percent == nil)
        #expect(abs(Double(wide.shown.midX) - 100) <= 0.5 && abs(Double(wide.shown.midY) - 100) <= 0.5 && abs(Double(wide.shown.width) - 168) < 0.5 && abs(Double(wide.shown.height) - 84) < 0.5, "shown at \(wide.shown)")
        #expect(wide.decoded == 168, "a 400 px image shown 168 px wide was decoded at \(wide.decoded)")
        let (small, _) = await Self.shown(try Self.png(4, 3))
        #expect(small.fit == 1 && small.zoom == 1 && Double(small.shown.width) == 4 && Double(small.shown.height) == 3, "a 4 × 3 image was enlarged to \(small.shown)")
        let (one, oneSeen) = await Self.shown(try Self.png(1, 1), in: (20, 20))
        #expect(oneSeen.outcomes == [.drawn(width: 1, height: 1)] && one.zoom == 1)
        wide.setFrameSize(NSSize(width: 80, height: 300))
        wide.layoutSubtreeIfNeeded()
        #expect(abs(wide.zoom - 48.0 / 400) < 0.0001 && abs(Double(wide.shown.midX) - 40) <= 0.5, "a resized pane did not fit its image again")
        wide.setFrameSize(NSSize(width: 20, height: 20))
        wide.layoutSubtreeIfNeeded()
        #expect(wide.zoom > 0 && wide.zoom.isFinite, "a pane smaller than the room around the image broke the fit")
    }

    /// Bytes that open before the view has room (its pane not yet laid out) are decoded once, when
    /// it has: never at a pixel first, drawn so, and again at its size.
    @Test func nothingIsDecodedBeforeTheViewHasRoom() async throws {
        let (view, seen) = Self.view(0, 0)
        view.show(try Self.png(300, 100), whole: { true }, fits: { _, _ in true })
        await Self.settled(view)
        #expect(view.source != nil && !view.isDrawn && seen.outcomes.isEmpty, "with no room it was drawn from \(view.decoded) px")
        view.setFrameSize(NSSize(width: 472, height: 524))
        view.layoutSubtreeIfNeeded()
        await Self.settled(view)
        #expect(seen.outcomes == [.drawn(width: 300, height: 100)] && view.decoded == 300 && view.isDrawn)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        #expect(view.decodes == 0, "a layout at the same room decoded it again")
    }

    /// ⌘+ and ⌘− step whole ratios of the image's own pixels, down to the fit and no further; ⌘0
    /// fits; zoomed in, the image is decoded again at the pixels it then shows, to its own at most.
    @Test func zoomStepsWholeRatiosBetweenTheFitAndTheCeiling() async throws {
        let (view, _) = await Self.shown(try Self.png(400, 200))
        var zooms = 0
        view.onZoom = { zooms += 1 }
        view.increaseFontSize(nil)
        #expect(view.zoom == 0.5 && view.percent == 50 && zooms == 1)
        view.increaseFontSize(nil)
        await Self.settled(view)
        #expect(view.zoom == 1 && view.percent == 100 && view.decoded == 400)
        for _ in 0 ..< 6 { view.increaseFontSize(nil) }
        await Self.settled(view)
        #expect(view.zoom == 8 && view.percent == 800 && view.decoded == 400, "zoomed to \(view.zoom), decoded \(view.decoded)")
        view.decreaseFontSize(nil)
        #expect(view.zoom == 4)
        view.resetFontSize(nil)
        #expect(abs(view.zoom - view.fit) < 0.0001 && view.percent == nil)
        view.decreaseFontSize(nil)
        #expect(abs(view.zoom - view.fit) < 0.0001 && view.percent == nil, "⌘− went under the fit")
        view.increaseFontSize(nil)
        view.decreaseFontSize(nil)
        #expect(view.percent == nil, "⌘+ then ⌘− did not end at the fit")
    }

    /// A 12,000 × 9,000 image is drawn from a bitmap the size of the pane, and zooms only as far as
    /// 8,192 pixels along its longer side.
    @Test func aHugeImageCostsOnlyThePixelsShown() async throws {
        let bytes = try #require(Self.file("public.jpeg", [try Self.picture(12000, 9000)]))
        let (view, seen) = await Self.shown(bytes, in: (632, 632))
        #expect(seen.outcomes == [.drawn(width: 12000, height: 9000)] && view.decoded == 600, "decoded at \(view.decoded)")
        for _ in 0 ..< 9 { view.increaseFontSize(nil) }
        await Self.settled(view)
        #expect(view.zoom == 0.5 && view.decoded == 6000, "zoomed to \(view.zoom), decoded \(view.decoded)")
    }

    /// Past the caller's ceiling nothing is decoded; bytes that are no image are said so; and after
    /// either the view holds nothing.
    @Test func tooManyPixelsAndNoImageAreSaidAndNothingIsHeld() async throws {
        let (large, largeSeen) = await Self.shown(try Self.png(300, 200)) { width, height in width * height < 50000 }
        #expect(largeSeen.outcomes == [.tooManyPixels(width: 300, height: 200)] && !large.isDrawn && large.source == nil && large.decoded == 0)
        let (broken, brokenSeen) = await Self.shown(try Self.png(300, 200).prefix(60))
        #expect(brokenSeen.outcomes == [.undecodable] && !broken.isDrawn && broken.source == nil)
    }

    /// A newer image takes the older one's place only once decoded; an answer for bytes shown
    /// before, or after the view was cleared, is dropped; cleared, nothing is held.
    @Test func aLateAnswerIsDroppedAndClearLetsGo() async throws {
        let (view, seen) = Self.view()
        view.show(try Self.png(400, 200), whole: { true }, fits: { _, _ in true })
        view.show(try Self.png(60, 40), whole: { true }, fits: { _, _ in true })
        await Self.settled(view)
        #expect(seen.outcomes == [.drawn(width: 60, height: 40)], "outcomes \(seen.outcomes)")
        view.show(try Self.png(400, 200), whole: { true }, fits: { _, _ in true })
        #expect(view.isDrawn && view.source?.width == 60, "the picture left before its replacement was decoded")
        view.clear()
        await Self.settled(view)
        #expect(seen.outcomes.count == 1 && !view.isDrawn && view.source == nil && view.percent == nil)
        view.increaseFontSize(nil)
        view.copy(nil)
    }

    /// Bytes replaced or let go while they are still being checked: the task checking them is
    /// cancelled, which is where the kit's walk of a large file ends (its `aCancelledWalkEnds`),
    /// and only the bytes that replaced them are drawn.
    @Test func bytesLetGoEndTheirCheck() async throws {
        let (view, seen) = Self.view()
        let png = try Self.png(60, 40)
        let lettingGo: [@MainActor () -> Void] = [{ view.clear() }, { view.show(png, whole: { true }, fits: { _, _ in true }) }]
        for letGo in lettingGo {
            let gate = DispatchSemaphore(value: 0), cancelled = Mutex<Bool?>(nil)
            view.show(png, whole: {
                gate.wait()
                cancelled.withLock { $0 = Task.isCancelled }
                return true
            }, fits: { _, _ in true })
            letGo()
            gate.signal()
            await Self.settled(view)
            #expect(cancelled.withLock { $0 } == true, "a check went on after its bytes were let go")
        }
        #expect(seen.outcomes == [.drawn(width: 60, height: 40)], "outcomes \(seen.outcomes)")
    }

    /// An animated file advances a frame each time its delay is up, by the injected clock, plays as
    /// many times as it says and rests on its last frame; under Reduce Motion it holds still, and
    /// moves again when motion is let. Each view here follows a setting of its own: the suite's
    /// tests run side by side in one process, and one that changed the app's setting (on on CI's
    /// Macs, off on the build Macs) stopped another's animation when it put it back.
    @Test func anAnimatedFileAdvancesByItsDelaysAndStopsAfterItsPlays() async throws {
        let frames = try [0.2, 0.5, 0.9].map { try Self.picture(8, 8, ink: $0) }
        let bytes = try #require(Self.file("com.compuserve.gif", frames, delays: [0.05, 0.2, 0.3], loops: 2))
        let (view, seen) = await Self.shown(bytes)
        #expect(seen.due.isEmpty, "an animated file in no window waited for its next frame")
        let window = Self.window(holding: view)
        #expect(view.playing == 0 && seen.due.map(\.seconds) == [0.05])
        var at: [Int] = [0]
        while at.count < 12, seen.due.count == at.count {
            seen.due[at.count - 1].work()
            await Self.settled(view)
            at.append(view.playing)
        }
        #expect(at == [0, 1, 2, 0, 1, 2] && seen.due.map(\.seconds) == [0.05, 0.2, 0.3, 0.05, 0.2], "frames \(at), delays \(seen.due.map(\.seconds))")
        let forever = try #require(Self.file("com.compuserve.gif", frames, delays: [0.05, 0.2, 0.3], loops: 0))
        let (loop, loopSeen) = await Self.shown(forever)
        let beside = Self.window(holding: loop), less = Motion(reduced: true)
        let (still, stillSeen) = await Self.shown(bytes, motion: less)
        window.contentView = still
        #expect(still.isDrawn && stillSeen.due.isEmpty && loopSeen.due.count == 1, "an animated file moved under Reduce Motion, or one beside it did not")
        less.reduced = false
        #expect(stillSeen.due.map(\.seconds) == [0.05] && loopSeen.due.count == 1, "motion let again: \(stillSeen.due.count) waits by its own view, \(loopSeen.due.count) by the one beside it")
        less.reduced = true
        #expect(stillSeen.cancelled > 0 && stillSeen.due.count == 1 && loopSeen.due.count == 1, "a setting a view does not follow stopped or started it")
        for turn in 0 ..< 7 {
            loopSeen.due[turn].work()
            await Self.settled(loop)
        }
        #expect(loop.playing == 1 && loopSeen.due.count == 8 && beside.contentView === loop, "a file that loops for ever stopped")
        loop.clear()
        #expect(loopSeen.cancelled > 0)
    }

    /// An animated file plays only while it can be seen. Hidden, in a hidden pane (a file tab
    /// behind another) or out of its window, no next frame is waited for; seen again, it goes on
    /// from the frame it stood on. A frame being decoded as it was hidden is not followed by another.
    @Test func anAnimatedFileStandsStillWhileItIsNotSeen() async throws {
        let frames = try [0.2, 0.5, 0.9].map { try Self.picture(8, 8, ink: $0) }
        let (view, seen) = await Self.shown(try #require(Self.file("com.compuserve.gif", frames, delays: [0.05, 0.2, 0.3], loops: 0)))
        let pane = NSView(frame: view.frame)
        pane.addSubview(view)
        let window = Self.window(holding: pane)
        try #require(seen.due.count == 1 && view.window === window)
        seen.due[0].work()
        await Self.settled(view)
        try #require(view.playing == 1 && seen.due.count == 2)
        let unseen: [(String, hide: @MainActor () -> Void, show: @MainActor () -> Void)] = [
            ("hidden", { view.isHidden = true }, { view.isHidden = false }), ("in a hidden pane", { pane.isHidden = true }, { pane.isHidden = false }),
            ("out of its window", { view.removeFromSuperview() }, { pane.addSubview(view) }),
        ]
        for (how, hide, show) in unseen {
            let (due, cancelled) = (seen.due.count, seen.cancelled)
            hide()
            #expect(seen.cancelled > cancelled && seen.due.count == due, "\(how), it went on waiting for its next frame")
            show()
            #expect(seen.due.count == due + 1 && seen.due[due].seconds == 0.2 && view.playing == 1, "seen again after being \(how), it did not go on")
        }
        let due = seen.due.count
        seen.due[due - 1].work()
        pane.isHidden = true
        await Self.settled(view)
        #expect(seen.due.count == due && view.playing == 2, "a frame decoded while hidden was followed by another")
        pane.isHidden = false
        #expect(seen.due.count == due + 1 && seen.due[due].seconds == 0.3)
    }

    /// ⌘C puts the file's own bytes on the pasteboard under its kind and, for a kind not every app
    /// reads, a PNG of the picture beside them; a PNG is both already. The view paints no ground of
    /// its own, in either look, so the pane's shows around and through the picture; a new look
    /// decodes nothing; right to left, the picture is not mirrored.
    @Test func copyTheLookAndTheDirection() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bytes = try Self.png(40, 30, clear: true)
        let (view, _) = await Self.shown(bytes)
        view.pasteboard = board
        view.copy(nil)
        #expect(board.data(forType: .png) == bytes && board.pasteboardItems?.count == 1 && board.pasteboardItems?.first?.types == [.png], "a PNG was copied as \(board.pasteboardItems?.first?.types ?? [])")
        let photo = try #require(Self.file("public.jpeg", [try Self.picture(40, 30)]))
        let (jpeg, _) = await Self.shown(photo)
        jpeg.pasteboard = board
        jpeg.copy(nil)
        #expect(board.data(forType: NSPasteboard.PasteboardType("public.jpeg")) == photo, "the file's own bytes were not copied")
        #expect(board.data(forType: .png) == nil && jpeg.decodes == 1, "the PNG was made on the main thread, as the copy was")
        await Self.settled(jpeg)
        #expect(board.pasteboardItems?.count == 1 && board.data(forType: NSPasteboard.PasteboardType("public.jpeg")) == photo)
        let pasted = try #require(board.data(forType: .png).flatMap { ImageSource($0) }, "no PNG of a JPEG was copied")
        #expect(pasted.type == "public.png" && pasted.width == 40 && pasted.height == 30)
        jpeg.clear()
        #expect(board.data(forType: .png) != nil, "a copy did not outlive the pane it was made in")
        let (again, _) = await Self.shown(photo)
        again.pasteboard = board
        again.copy(nil)
        board.clearContents()
        board.setString("copied since", forType: .string)
        await Self.settled(again)
        #expect(board.string(forType: .string) == "copied since" && board.data(forType: .png) == nil, "a PNG made late replaced what was copied after it")
        let decoded = view.decoded
        view.look = .dark
        #expect(view.layer?.backgroundColor == nil && !view.scrolls.drawsBackground && !view.scrolls.contentView.drawsBackground && !view.isOpaque, "the image painted a ground of its own")
        #expect(view.look == .dark && view.decodes == 0 && view.decoded == decoded && view.isDrawn)
        view.userInterfaceLayoutDirection = .rightToLeft
        #expect(view.userInterfaceLayoutDirection == .leftToRight)
    }

    /// A zoomed image larger than the pane scrolls both ways under the kit's quiet scrollers, in
    /// the look's ink, so a mouse pans it; fitted, neither shows. The one along the foot draws its
    /// 6 pt thumb at the far edge and is grabbed anywhere across its track.
    @Test func aZoomedImageHasTheQuietScrollersBothWays() async throws {
        let (view, _) = await Self.shown(try Self.png(400, 300))
        let scroll = view.scrolls, sideways = try #require(scroll.sideways)
        scroll.layoutSubtreeIfNeeded()
        #expect(scroll.horizontalScroller === sideways && scroll.verticalScroller === scroll.scroller && sideways.isHidden && scroll.scroller.isHidden, "a fitted image showed a scroller")
        for _ in 0 ..< 4 { view.increaseFontSize(nil) }
        view.layoutSubtreeIfNeeded()
        #expect(view.zoom == 4 && !sideways.isHidden && !scroll.scroller.isHidden && sideways.knobProportion < 1 && scroll.scroller.knobProportion < 1, "zoomed past the pane, it has no scrollers")
        let thumb = sideways.thumb
        #expect(Double(thumb.height) == ScrollerStyle.thumb && Double(sideways.bounds.maxY - thumb.maxY) == ScrollerStyle.edge && thumb.width > 0 && thumb.width < sideways.bounds.width, "the thumb along the foot is \(thumb) in \(sideways.bounds)")
        #expect(sideways.grabsThumb(at: NSPoint(x: thumb.midX, y: sideways.bounds.minY + 1)) && !sideways.grabsThumb(at: NSPoint(x: thumb.maxX + 20, y: thumb.midY)))
        let upright = scroll.scroller.thumb
        #expect(Double(upright.width) == ScrollerStyle.thumb && Double(scroll.scroller.bounds.maxX - upright.maxX) == ScrollerStyle.edge)
        let before = view.shown.origin
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX + 10, y: scroll.contentView.bounds.minY + 10))
        #expect(view.shown.origin != before, "a zoomed image did not pan")
        view.look = .dark
        #expect(sideways.look == .dark && scroll.scroller.look == .dark)
        view.resetFontSize(nil)
        view.layoutSubtreeIfNeeded()
        #expect(sideways.isHidden && scroll.scroller.isHidden)
    }

    /// The image sits on whole screen pixels at one screen pixel an image pixel, at 1x and at 2x
    /// alike and whether the room left over is even or odd, so it is never blurred across two.
    @Test func atItsOwnSizeItSitsOnWholePixels() async throws {
        for (width, height, pane) in [(40, 30, 201.0), (41, 31, 200.0), (41, 30, 201.0), (300, 100, 333.0)] {
            let (view, _) = await Self.shown(try Self.png(width, height), in: (pane, pane))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: pane, height: pane), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView?.addSubview(view)
            view.layoutSubtreeIfNeeded()
            let scale = Double(window.backingScaleFactor), shown = view.shown
            #expect(view.zoom == 1 && Double(shown.width) * scale == Double(width) && Double(shown.height) * scale == Double(height), "\(width) × \(height) is shown \(shown.size) at \(scale)x")
            for edge in [shown.minX, shown.minY] {
                #expect((Double(edge) * scale).rounded() == Double(edge) * scale, "\(width) × \(height) in \(pane) pt begins at \(edge) pt, between two pixels at \(scale)x")
            }
            #expect(abs(Double(shown.midX) - pane / 2) <= 0.5 / scale + 0.001 && abs(Double(shown.midY) - pane / 2) <= 0.5 / scale + 0.001, "\(width) × \(height) is centred at \(shown.midX), \(shown.midY) in \(pane) pt")
        }
    }
}
