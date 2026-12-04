import SailAPI
import SailTerminalWire
@testable import SailFiles
import Testing

/// An image file in a file pane (the spec `sail-app-shows-an-image-file`): told by its bytes, read
/// to its end by the one ranged read, followed from its start, and never typed in.
struct ImageFileTests {
    typealias Pane = OpenFileTests.Pane

    static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    static func box(_ brand: String) -> [UInt8] {
        [0, 0, 0, 0x1C] + Array("ftyp\(brand)".utf8) + [0, 0, 0, 0]
    }

    static let heads: [(ImageKind, [UInt8])] = [
        (.png, png + [0, 0, 0, 0x0D]), (.jpeg, [0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10]), (.gif, Array("GIF89a".utf8) + [1, 0, 1, 0]), (.gif, Array("GIF87a".utf8)),
        (.webp, Array("RIFF".utf8) + [0x24, 0, 0, 0] + Array("WEBPVP8 ".utf8)), (.avif, box("avif")), (.avif, box("avis")), (.heif, box("heic")), (.heif, box("mif1")),
        (.tiff, [0x49, 0x49, 0x2A, 0x00, 8, 0, 0, 0]), (.tiff, [0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8]), (.bmp, Array("BM".utf8) + [0x46, 0, 0, 0, 0, 0, 0, 0, 0x36, 0]), (.ico, [0, 0, 1, 0, 1, 0]),
    ]

    @Test func everyKindIsToldByItsFirstBytes() {
        for (kind, head) in Self.heads {
            #expect(ImageKind.of(head) == kind, "\(kind) was not told by its bytes")
            #expect(ImageKind.of(head + [UInt8](repeating: 7, count: 300)) == kind)
        }
        #expect(Set(Self.heads.map(\.0)) == Set(ImageKind.allCases), "a kind has no bytes here")
        #expect(ImageKind.png.phrase == "a PNG image" && ImageKind.avif.phrase == "an AVIF image" && ImageKind.heif.phrase == "an HEIF image" && ImageKind.ico.phrase == "an ICO image" && ImageKind.webp.phrase == "a WebP image")
    }

    /// What only looks like an image at a glance is none: a cut signature, a video's `ftyp`, a RIFF
    /// that is sound, letters that happen to be "BM", SVG, nothing at all.
    @Test func whatIsNotAnImageIsNone() {
        let none: [[UInt8]] = [
            [], [0x89], Array(Self.png.prefix(7)), [0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3], [0xFF, 0xD8], Array("GIF8".utf8), Array("GIF90a".utf8),
            Self.box("isom"), Self.box("mp42"), Array(Self.box("avif").prefix(11)), Array("RIFF".utf8) + [0x24, 0, 0, 0] + Array("WAVEfmt ".utf8),
            Array("BMW drivers, a study".utf8), Array("BM".utf8) + [1, 2, 3, 4], Array("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8), [0, 0, 2, 0, 1, 0],
        ]
        for bytes in none {
            #expect(ImageKind.of(bytes) == nil, "\(bytes.prefix(12)) was taken as an image")
        }
    }

    @Test func theCeilingIsPixelsSaidNotBytesHeld() {
        #expect(ImageKind.fits(width: 1, height: 1) && ImageKind.fits(width: 12000, height: 9000) && ImageKind.fits(width: 16000, height: 8000))
        #expect(!ImageKind.fits(width: 16000, height: 8001) && !ImageKind.fits(width: 0, height: 10) && !ImageKind.fits(width: 10, height: -1))
        #expect(!ImageKind.fits(width: .max, height: .max), "a product past Int64 was taken as small")
        #expect(ImageKind.overTheCeiling("map.png", width: 20000, height: 10000) == "map.png is 20000 × 10000 pixels. Sail shows images up to 128 megapixels.")
        #expect(ImageKind.png.line(width: 1920, height: 1080, bytes: 421_888) == "PNG · 1920 × 1080 · 412 KB")
    }

    /// An image is read to its end in the read's own frames, never cancelled at the first bytes,
    /// and handed over whole once; while it arrives the pane can say how far it is.
    @Test func anImageIsReadToItsEndAndHandedOverWhole() throws {
        let bytes = Self.png + [UInt8](repeating: 0, count: 700_000)
        var pane = Pane("/home/dev/workspace/chart.png", size: bytes.count)
        let id = try #require(pane.lastRead)
        #expect(pane.file.progress == nil)
        pane.take(pane.file.receive(.data(id: id, version: "v1", bytes: Array(bytes[..<262_144]), eof: false, whole: false, digest: "")))
        #expect(pane.file.state == .reading && pane.asked == [.read(id: id, path: "/home/dev/workspace/chart.png")], "an image's read was cancelled")
        #expect(pane.file.progress?.read == 262_144 && pane.file.progress?.of == Int64(bytes.count))
        pane.take(pane.file.receive(.data(id: id, version: "v1", bytes: Array(bytes[262_144...]), eof: true, whole: true, digest: "d1")))
        #expect(pane.file.state == .image(.png, bytes: Int64(bytes.count)) && pane.said == [.image(bytes, .png)])
        #expect(!pane.file.canType && pane.file.clean && pane.file.version == "v1" && pane.file.progress == nil && !pane.file.asked(id))
        #expect(pane.file.save("typed", taken: 0) == OpenFile.Step(), "an image was written")
    }

    /// The kind is the bytes': a `.txt` holding a PNG is drawn, a `.png` holding text is text, and
    /// text that begins with an image's letters is text.
    @Test func theNameDecidesNothing() {
        var lying = Pane("/home/dev/workspace/notes.txt", size: 20)
        lying.answer(Self.png + [0, 0, 0, 0x0D])
        #expect(lying.file.state == .image(.png, bytes: 12))
        var text = Pane("/home/dev/workspace/chart.png", size: 5)
        text.answer(Array("hello".utf8))
        #expect(text.file.state == .text && text.text == "hello")
        var letters = Pane("/home/dev/workspace/about.gif", size: 30)
        letters.answer(Array("GIF89a is how a GIF begins.\n".utf8))
        #expect(letters.file.state == .text && letters.file.canType && letters.said.allSatisfy { if case .image = $0 { false } else { true } })
    }

    /// Bytes that read as text for the first 64 KiB and then prove an image: what the view took as
    /// text is dropped before the image is handed over.
    @Test func textShownBeforeTheBytesProveAnImageIsDropped() {
        let bytes = Array("GIF89a".utf8) + [UInt8](repeating: 0x61, count: 70_000) + [0xFF, 0xFE]
        var pane = Pane("/home/dev/workspace/odd.gif", size: bytes.count)
        pane.answer(bytes, chunk: 66_000)
        #expect(pane.file.state == .image(.gif, bytes: Int64(bytes.count)) && pane.text.isEmpty)
        #expect(pane.said.suffix(2) == [.restarted, .image(bytes, .gif)])
    }

    /// The watch names an open image: it is read again from its start and decided anew, whether it
    /// is another image, text now, or nothing an image; a change named mid-read is read after it.
    @Test func aChangedImageIsReadAgainAndDecidedAnew() throws {
        let one = Self.png + [1, 2, 3, 0], two: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10]
        var pane = Pane("/home/dev/workspace/chart.png", size: one.count)
        pane.take(pane.file.changed())
        #expect(pane.asked.count == 1, "a change named mid-read was read at once")
        pane.answer(one)
        let again = try #require(pane.lastRead)
        #expect(pane.asked.count == 2 && pane.asked.last == .read(id: again, path: "/home/dev/workspace/chart.png"))
        pane.answer(two, version: "v2")
        #expect(pane.file.state == .image(.jpeg, bytes: 6) && pane.said.last == .image(two, .jpeg) && pane.file.version == "v2")
        pane.take(pane.file.changed())
        #expect(pane.file.state == .image(.jpeg, bytes: 6), "the image left the pane while its file was read again")
        pane.answer(Array("now text\n".utf8), version: "v3")
        #expect(pane.file.state == .text && pane.text == "now text\n" && pane.file.canType)
        pane.take(pane.file.changed())
        pane.answer(one, version: "v4")
        #expect(pane.file.state == .image(.png, bytes: 12) && pane.said.suffix(2) == [.restarted, .image(one, .png)] && !pane.file.canType && pane.text.isEmpty)
        pane.take(pane.file.changed())
        pane.answer([0x7F, 0x45, 0x4C, 0x46, 0, 1], version: "v5")
        #expect(pane.file.state == .notText("chart.png isn't text: an ELF program, 6 bytes."))
        let reads = pane.asked.count
        pane.take(pane.file.changed())
        #expect(pane.asked.count == reads, "a file that is no image any more was still followed as one")
    }

    /// Typed text is never replaced by an image: the pane says the file changed, as for any bytes.
    @Test func typedTextIsNeverReplacedByAnImage() {
        var pane = OpenFileTests.opened("one\n")
        pane.type("mine\n")
        pane.take(pane.file.changed())
        pane.answer(Self.png + [0, 0, 0, 0x0D], version: "v2")
        #expect(pane.file.state == .text && pane.file.note == .changed && pane.text == "mine\n")
    }

    /// The system could not draw it: the sentence, never an empty pane; and the file is still
    /// followed, since one cut short is often one still being written.
    @Test func anImageTheSystemCannotDrawIsASentenceAndStillFollowed() {
        let bytes = Self.png + [0, 0, 0, 0x0D]
        var pane = Pane("/home/dev/workspace/chart.png", size: bytes.count)
        pane.file.undrawn(.undecodable)
        #expect(pane.file.state == .reading, "a pane that holds no image was told one could not be drawn")
        pane.answer(bytes)
        pane.file.undrawn(.undecodable)
        #expect(pane.file.state == .notText("chart.png isn't text: a PNG image, 12 bytes. Sail could not draw it."))
        pane.take(pane.file.changed())
        pane.answer(bytes + [9], version: "v2")
        #expect(pane.file.state == .image(.png, bytes: 13) && pane.said.last == .image(bytes + [9], .png))
        pane.file.undrawn(.tooManyPixels(width: 30000, height: 30000))
        #expect(pane.file.state == .tooLarge("chart.png is 30000 × 30000 pixels. Sail shows images up to 128 megapixels."))
        pane.take(pane.file.changed())
        pane.answer(bytes, version: "v3")
        #expect(pane.file.state == .image(.png, bytes: 12))
    }

    /// Deleted, the pane says so and keeps the picture, as a clean text file keeps its text; back
    /// again, it is drawn and the line goes. A first read refused is the refusal's words.
    @Test func aDeletedImageSaysSoAndComesBack() throws {
        let bytes = Self.png + [0, 0, 0, 0x0D]
        var pane = Pane("/home/dev/workspace/chart.png", size: bytes.count)
        pane.answer(bytes)
        pane.take(pane.file.changed())
        pane.take(pane.file.receive(.refused(id: try #require(pane.lastRead), kind: .known(.notFound), message: "chart.png is gone.")))
        #expect(pane.file.state == .image(.png, bytes: 12) && pane.file.note == .deleted)
        pane.take(pane.file.changed())
        pane.answer(bytes, version: "v2")
        #expect(pane.file.state == .image(.png, bytes: 12) && pane.file.note == .none)
        var refused = Pane("/home/dev/workspace/chart.png", size: bytes.count)
        refused.take(refused.file.receive(.refused(id: try #require(refused.lastRead), kind: .known(.notPermitted), message: "You can't read chart.png.")))
        #expect(refused.file.state == .refused("You can't read chart.png."))
    }

    /// The connection dropped and came back: an image is read again from its start; a torn read
    /// (the file changed under it) is asked again at the watch's next tick; one that ends short of
    /// the file's end hands nothing over.
    @Test func anImageSurvivesTheConnectionAndATornRead() throws {
        let bytes = Self.png + [0, 0, 0, 0x0D]
        var pane = Pane("/home/dev/workspace/chart.png", size: bytes.count)
        pane.answer(bytes)
        pane.file.disconnected()
        pane.take(pane.file.admitted())
        let second = try #require(pane.lastRead)
        #expect(pane.asked.count == 2 && pane.file.asked(second))
        pane.take(pane.file.receive(.refused(id: second, kind: .known(.changed), message: "chart.png changed while it was read.")))
        #expect(pane.file.state == .image(.png, bytes: 12) && pane.asked.count == 2)
        pane.take(pane.file.tick())
        #expect(pane.asked.count == 3)
        let id = try #require(pane.lastRead), handed = pane.said.count
        pane.take(pane.file.receive(.data(id: id, version: "v2", bytes: bytes, eof: false, whole: false, digest: "d")))
        #expect(pane.said.count == handed && !pane.file.asked(id) && pane.file.version == "v1", "a read short of the file's end was drawn")
    }

    static let path: FileName = "/home/dev/workspace/photo.png"
    static let read = Int(OpenFile.limit)

    /// One read's answer: `count` bytes, the first of them `head`, as its one last frame.
    static func part(_ id: Int32, _ count: Int, head: [UInt8] = [], eof: Bool, version: String = "v1") -> OpenFile.Answer {
        .data(id: id, version: version, bytes: head + [UInt8](repeating: 0, count: count - head.count), eof: eof, whole: false, digest: "d")
    }

    /// An image over one read's 20 MiB is read on from where each read stopped, to its end, and
    /// handed over whole; while it arrives the pane can say how far it is.
    @Test func anImageOverOneReadIsReadOnByOffset() throws {
        let size = 2 * Self.read + 5000
        var pane = Pane(Self.path, size: size)
        let first = try #require(pane.lastRead)
        pane.take(pane.file.receive(.data(id: first, version: "v1", bytes: Self.png + [UInt8](repeating: 0, count: 262_136), eof: false, whole: false, digest: "")))
        #expect(pane.file.state == .reading && pane.asked == [.read(id: first, path: Self.path)], "an image over one read was not read on")
        pane.take(pane.file.receive(Self.part(first, Self.read - 262_144, eof: false)))
        let second = try #require(pane.lastRead)
        #expect(second != first && pane.asked.last == .read(id: second, path: Self.path, from: OpenFile.limit) && !pane.file.asked(first) && pane.file.asked(second))
        #expect(pane.file.progress?.read == OpenFile.limit && pane.file.progress?.of == Int64(size) && pane.said.isEmpty)
        pane.take(pane.file.receive(Self.part(second, Self.read, eof: false)))
        let third = try #require(pane.lastRead)
        #expect(pane.asked.last == .read(id: third, path: Self.path, from: 2 * OpenFile.limit))
        pane.take(pane.file.receive(Self.part(third, 5000, eof: true)))
        #expect(pane.file.state == .image(.png, bytes: Int64(size)) && pane.said == [.image(Self.png + [UInt8](repeating: 0, count: size - 8), .png)] && pane.asked.count == 3)
        #expect(pane.file.version == "v1" && pane.file.progress == nil)
    }

    /// A file that changed between two of an image's reads is read again from its start: the two
    /// halves of two files are never drawn as one. A read that ended short of its limit and of the
    /// file's end is the sentence, not a pane left reading, and its next change is read.
    @Test func anImageChangedBetweenItsReadsIsReadFromItsStart() throws {
        var pane = Pane(Self.path, size: 2 * Self.read)
        pane.take(pane.file.receive(Self.part(try #require(pane.lastRead), Self.read, head: Self.png, eof: false)))
        let second = try #require(pane.lastRead)
        pane.take(pane.file.receive(Self.part(second, Self.read, eof: true, version: "v2")))
        let again = try #require(pane.lastRead)
        #expect(pane.asked.last == .read(id: again, path: Self.path) && again != second && pane.said.isEmpty && pane.file.state == .reading)
        #expect(pane.file.progress == nil, "the bytes of the file that was were kept")
        pane.take(pane.file.receive(Self.part(again, Self.read, head: Self.png, eof: false, version: "v2")))
        let torn = try #require(pane.lastRead)
        pane.take(pane.file.receive(Self.part(torn, 4096, eof: false, version: "v2")))
        #expect(pane.said.isEmpty && !pane.file.asked(torn) && pane.asked.count == 4, "a read short of its limit and of the file's end was read on or drawn")
        #expect(pane.file.state == .notText("photo.png isn't text: a PNG image, 40 MB. Sail could not draw it."), "a read that ended short left the pane \(pane.file.state)")
        pane.take(pane.file.changed())
        let after = try #require(pane.lastRead)
        #expect(pane.asked.count == 5 && pane.asked.last == .read(id: after, path: Self.path), "a change after a short read was not read")
    }

    /// The same on a first open, where nothing was followed yet: the sentence, and followed; a
    /// change named while such a read was under way is read when it ends.
    @Test func aFirstReadThatEndsShortIsTheSentence() throws {
        var pane = Pane(Self.path, size: 9000)
        let first = try #require(pane.lastRead)
        pane.take(pane.file.receive(Self.part(first, 4096, head: Self.png, eof: false)))
        #expect(pane.file.state == .notText("photo.png isn't text: a PNG image, 8.8 KB. Sail could not draw it.") && pane.said.isEmpty && !pane.file.asked(first))
        pane.take(pane.file.changed())
        let second = try #require(pane.lastRead)
        #expect(pane.asked.count == 2 && pane.asked.last == .read(id: second, path: Self.path))
        pane.take(pane.file.changed())
        pane.take(pane.file.receive(Self.part(second, 4096, head: Self.png, eof: false)))
        let third = try #require(pane.lastRead)
        #expect(pane.asked.count == 3 && third != second && pane.file.asked(third), "a change named during a read that ended short was not read")
    }

    /// Past 64 MB an image is not read: by the listing's size, said at its first bytes and the read
    /// cancelled; grown past it since, said where the bytes pass it. It says "images", and it is
    /// followed, as an image is.
    @Test func anImageOverTheBytesCeilingIsTheSentence() throws {
        var listed = Pane(Self.path, size: 80 * 1024 * 1024)
        let id = try #require(listed.lastRead)
        listed.take(listed.file.receive(.data(id: id, version: "v1", bytes: Self.png + [0, 0, 0, 0x0D], eof: false, whole: false, digest: "")))
        #expect(listed.file.state == .tooLarge("photo.png is 80 MB. Sail shows images up to 64 MB.") && listed.asked.last == .cancel(id: id) && listed.said.isEmpty)
        listed.take(listed.file.changed())
        #expect(listed.asked.last == .read(id: try #require(listed.lastRead), path: Self.path) && listed.asked.count == 3, "an image over the ceiling was not followed")
        #expect(ImageKind.mostBytes == 64 * 1024 * 1024 && ImageKind.overTheBytes("a.gif", ImageKind.mostBytes + 1) == "a.gif is 64 MB. Sail shows images up to 64 MB.")
        var grown = Pane(Self.path, size: 1024)
        grown.take(grown.file.receive(Self.part(try #require(grown.lastRead), Self.read, head: Self.png, eof: false)))
        grown.take(grown.file.receive(Self.part(try #require(grown.lastRead), Self.read, eof: false)))
        grown.take(grown.file.receive(Self.part(try #require(grown.lastRead), Self.read, eof: false)))
        let last = try #require(grown.lastRead)
        #expect(grown.asked.last == .read(id: last, path: Self.path, from: 3 * OpenFile.limit) && grown.file.state == .reading)
        grown.take(grown.file.receive(.data(id: last, version: "v1", bytes: [UInt8](repeating: 0, count: 4 * 1024 * 1024), eof: false, whole: false, digest: "")))
        #expect(grown.file.state == .reading && grown.asked.last == .read(id: last, path: Self.path, from: 3 * OpenFile.limit), "exactly 64 MB was refused")
        grown.take(grown.file.receive(.data(id: last, version: "v1", bytes: [1], eof: false, whole: false, digest: "")))
        #expect(grown.file.state == .tooLarge("photo.png is now over 64 MB. Sail shows images up to 64 MB.") && grown.asked.last == .cancel(id: last) && grown.said.isEmpty)
        var atItsEnd = Pane(Self.path, size: 1024)
        for _ in 0 ..< 3 { atItsEnd.take(atItsEnd.file.receive(Self.part(try #require(atItsEnd.lastRead), Self.read, head: Self.png, eof: false))) }
        atItsEnd.take(atItsEnd.file.receive(Self.part(try #require(atItsEnd.lastRead), 4 * 1024 * 1024 + 1, eof: true)))
        #expect(atItsEnd.file.state == .tooLarge("photo.png is now over 64 MB. Sail shows images up to 64 MB.") && atItsEnd.said.isEmpty, "a last frame took an image past the ceiling")
    }

    static func chunk(_ name: String, _ data: [UInt8] = []) -> [UInt8] {
        [0, 0, 0, UInt8(data.count)] + Array(name.utf8) + data + [0xDE, 0xAD, 0xBE, 0xEF]
    }

    static func atom(_ name: String, _ data: [UInt8] = []) -> [UInt8] {
        [0, 0, 0, UInt8(8 + data.count)] + Array(name.utf8) + data
    }

    /// An AVIF of 70 bytes whose item table places `items` items, the first `length` bytes at `at`.
    static func placed(at: UInt8, length: UInt8, items: UInt8 = 1) -> [UInt8] {
        let table = atom("iloc", [0, 0, 0, 0, 0x44, 0, 0, items] + [0, 1, 0, 0, 0, 1, 0, 0, 0, at, 0, 0, 0, length])
        return atom("ftyp", Array("avif".utf8) + [0, 0, 0, 0]) + atom("meta", [0, 0, 0, 0] + table) + atom("mdat", [5, 6, 7, 8])
    }

    /// `parts` end to end: one typed call, where a chain of `+` over literals costs the compiler
    /// more time than it allows itself.
    static func bytes(_ parts: [UInt8]...) -> [UInt8] {
        parts.flatMap(\.self)
    }

    /// A whole file of each kind, as small as its format allows, written by hand: its lengths are
    /// real, its pixels are not.
    static let wholes: [(ImageKind, [UInt8])] = [
        (.png, bytes(png, chunk("IHDR", [UInt8](repeating: 1, count: 13)), chunk("IDAT", [9, 9, 9, 9, 9]), chunk("IEND"))),
        (.jpeg, [0xFF, 0xD8, 0xFF, 0xE1, 0, 8, 0xFF, 0xD8, 0xFF, 0xD9, 7, 7, 0xFF, 0xDB, 0, 4, 1, 2, 0xFF, 0xDA, 0, 4, 1, 2, 0x12, 0xFF, 0x00, 0x34, 0xFF, 0xD3, 0x56, 0xFF, 0xFF, 0xD9]),
        (.gif, bytes(Array("GIF89a".utf8), [1, 0, 1, 0, 0x80, 0, 0], [0, 0, 0, 255, 255, 255], [0x21, 0xF9, 4, 0, 5, 0, 0, 0], [0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0x80, 1, 2, 3, 4, 5, 6, 2, 2, 0x4C, 1, 0, 0x3B])),
        (.webp, bytes(Array("RIFF".utf8), [0x10, 0, 0, 0], Array("WEBPVP8L".utf8), [4, 0, 0, 0, 1, 2, 3, 4])),
        (.avif, bytes(atom("ftyp", Array("avif".utf8) + [0, 0, 0, 0]), atom("meta", [1, 2, 3, 4]), [0, 0, 0, 1], Array("mdat".utf8), [0, 0, 0, 0, 0, 0, 0, 0x14, 5, 6, 7, 8])),
        (.heif, bytes(atom("ftyp", Array("heic".utf8) + [0, 0, 0, 0]), atom("meta", [1, 2, 3, 4]), atom("mdat", [5, 6, 7, 8]))),
        (.tiff, bytes([0x49, 0x49, 0x2A, 0, 12, 0, 0, 0, 5, 6, 7, 8], [3, 0], [0x11, 1, 4, 0, 1, 0, 0, 0, 8, 0, 0, 0], [0x17, 1, 4, 0, 1, 0, 0, 0, 4, 0, 0, 0], [0x0E, 1, 2, 0, 6, 0, 0, 0, 54, 0, 0, 0], [0, 0, 0, 0], Array("a tide".utf8))),
        (.tiff, bytes([0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 12, 5, 6, 7, 8], [0, 2], [1, 0x44, 0, 3, 0, 0, 0, 1, 0, 8, 0, 0], [1, 0x45, 0, 3, 0, 0, 0, 1, 0, 4, 0, 0], [0, 0, 0, 0])),
        (.bmp, bytes(Array("BM".utf8), [30, 0, 0, 0, 0, 0, 0, 0, 26, 0, 0, 0], [UInt8](repeating: 3, count: 16))),
        (.ico, bytes([0, 0, 1, 0, 1, 0], [1, 1, 0, 0, 1, 0, 32, 0, 4, 0, 0, 0, 22, 0, 0, 0], [1, 2, 3, 4])),
    ]

    /// A file is whole or it is not drawn: each kind's whole file is whole, with or without bytes
    /// after it where its format ends itself, and every cut of it is not. The one cut that reads as
    /// whole is between two boxes of an AVIF or HEIF, where no box is cut and so no part of a
    /// picture's pixels is there to draw, unless its table of items says they were; and a last box that says it runs to the file's end is
    /// taken at its word, since nothing in the file says where that was.
    @Test func aFileCutShortIsNotWhole() {
        for (kind, whole) in Self.wholes {
            #expect(ImageKind.of(whole) == kind && kind.holdsWhole(whole), "a whole \(kind) was not taken as whole")
            let betweenBoxes = kind == .avif || kind == .heif ? [16, 28] : []
            for length in 0 ..< whole.count where !betweenBoxes.contains(length) {
                #expect(!kind.holdsWhole(Array(whole[..<length])), "\(kind) cut to \(length) of \(whole.count) bytes was taken as whole")
            }
            if [.png, .jpeg, .gif, .webp, .tiff, .bmp, .ico].contains(kind) { #expect(kind.holdsWhole(whole + [1, 2, 3]), "bytes after a whole \(kind) refused it") }
        }
        #expect(Set(Self.wholes.map(\.0)) == Set(ImageKind.allCases), "a kind has no whole file here")
        #expect(ImageKind.heif.holdsWhole(Self.atom("ftyp", Array("heic".utf8) + [0, 0, 0, 0]) + [0, 0, 0, 0] + Array("mdat".utf8) + [5, 6]))
        for (length, whole) in [(4, true), (5, false)] {
            #expect(ImageKind.avif.holdsWhole(Self.placed(at: 66, length: UInt8(length))) == whole, "an item of \(length) bytes at 66 of 70")
        }
        #expect(!ImageKind.avif.holdsWhole(Array(Self.placed(at: 66, length: 4)[..<58])), "an AVIF cut between its table and its pixels was taken as whole")
        #expect(!ImageKind.avif.holdsWhole(Self.placed(at: 66, length: 4, items: 9)), "a table that says it lists more items than it holds was taken as whole")
    }

    /// Lengths that lie cost nothing and prove nothing: a box, a chunk or a table that says it is
    /// longer than the bytes, directories that name each other in a ring, a mark that is none.
    @Test func lengthsThatLieAreNotWhole() {
        let ring: [UInt8] = Self.bytes([0x49, 0x49, 0x2A, 0, 8, 0, 0, 0], [1, 0], [0x11, 1, 4, 0, 1, 0, 0, 0, 0, 0, 0, 0], [8, 0, 0, 0])
        let lying: [(ImageKind, [UInt8])] = [
            (.png, Self.bytes(Self.png, [0xFF, 0xFF, 0xFF, 0xFF], Array("IEND".utf8), [0, 0, 0, 0])), (.png, Self.bytes(Self.png, Self.chunk("IHDR"), Array("IEND".utf8))),
            (.jpeg, [0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xFF, 0xFF, 0xD9]), (.jpeg, [0xFF, 0xD8, 0x12, 0x34, 0xFF, 0xD9]), (.jpeg, [0xFF, 0xD8, 0xFF, 0xE0, 0, 1, 0xFF, 0xD9]),
            (.gif, Self.bytes(Array("GIF89a".utf8), [1, 0, 1, 0, 0x87, 0, 0, 0x3B])), (.gif, Self.bytes(Array("GIF89a".utf8), [1, 0, 1, 0, 0, 0, 0, 0x99, 0x3B])),
            (.webp, Self.bytes(Array("RIFF".utf8), [0xFF, 0xFF, 0xFF, 0x7F], Array("WEBPVP8L".utf8))),
            (.heif, Self.bytes(Self.box("heic"), [0, 0, 0, 4], Array("meta".utf8))), (.avif, Self.bytes(Self.atom("ftyp", Array("avif".utf8) + [0, 0, 0, 0]), [0, 0, 0, 1], Array("mdat".utf8), [0xFF, 0, 0, 0, 0, 0, 0, 0x10])),
            (.tiff, ring), (.tiff, [0x49, 0x49, 0x2A, 0, 0, 0, 0, 0]), (.tiff, Self.bytes([0x49, 0x49, 0x2A, 0, 8, 0, 0, 0], [1, 0], [0x11, 1, 4, 0, 0xFF, 0xFF, 0xFF, 0x3F, 8, 0, 0, 0], [0, 0, 0, 0])),
            (.tiff, Self.bytes([0x49, 0x49, 0x2A, 0, 8, 0, 0, 0], [2, 0], [0x11, 1, 4, 0, 1, 0, 0, 0, 8, 0, 0, 0], [0x17, 1, 4, 0, 1, 0, 0, 0, 99, 0, 0, 0], [0, 0, 0, 0])),
            (.tiff, Self.stripPastANumber), (.avif, Self.bytes(Self.atom("ftyp", Array("avif".utf8) + [0, 0, 0, 0]), [0, 0, 0, 1], Array("mdat".utf8), [0, 0, 0, 0, 0, 0, 0, 8])),
            (.bmp, Self.bytes(Array("BM".utf8), [0, 0, 0, 0, 0, 0, 0, 0, 26, 0, 0, 0])), (.ico, [0, 0, 1, 0, 0, 0]), (.ico, Self.bytes([0, 0, 1, 0, 1, 0], [1, 1, 0, 0, 1, 0, 32, 0, 0xFF, 0xFF, 0xFF, 0x7F, 22, 0, 0, 0], [1, 2, 3, 4])),
        ]
        for (kind, bytes) in lying {
            #expect(!kind.holdsWhole(bytes), "\(kind) of \(bytes.count) lying bytes was taken as whole")
        }
        for kind in ImageKind.allCases { #expect(!kind.holdsWhole([])) }
    }

    static func little(_ number: Int) -> [UInt8] {
        (0 ..< 4).map { UInt8(number >> (8 * $0) & 0xFF) }
    }

    static func big(_ number: Int) -> [UInt8] {
        little(number).reversed()
    }

    /// A TIFF of 46 bytes whose one strip is at, and as long as, the largest number eight bytes
    /// hold: their sum is more than any number.
    static let stripPastANumber: [UInt8] = bytes(
        [0x49, 0x49, 0x2A, 0, 8, 0, 0, 0], [2, 0], [0x11, 1, 5, 0, 1, 0, 0, 0, 0x26, 0, 0, 0], [0x17, 1, 5, 0, 1, 0, 0, 0, 0x26, 0, 0, 0], [0, 0, 0, 0],
        [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]
    )

    /// A TIFF of `size` bytes whose one directory has `fields` fields, each naming the same list
    /// of strips: every byte of the file after its first sixteen.
    static func oneListNamedByEveryField(fields: Int, size: Int) -> [UInt8] {
        let directory = bytes([0x49, 0x49, 0x2A, 0, 8, 0, 0, 0], Array(little(fields)[..<2]), (0 ..< fields).flatMap { _ in bytes([0x11, 1, 1, 0], little(size - 16), [8, 0, 0, 0]) }, [0, 0, 0, 0])
        return directory + [UInt8](repeating: 0, count: size - directory.count)
    }

    /// A TIFF whose directory names itself as the next, with `strips` strips listed whole inside
    /// the file: each turn of the ring would read both lists again.
    static func aRingWithItsStrips(_ strips: Int) -> [UInt8] {
        bytes([0x49, 0x49, 0x2A, 0, 8, 0, 0, 0], [2, 0], bytes([0x11, 1, 3, 0], little(strips), little(38)), bytes([0x17, 1, 3, 0], little(strips), little(38 + 2 * strips)), [8, 0, 0, 0], [UInt8](repeating: 0, count: 4 * strips))
    }

    /// An AVIF whose table lists `items` items of `runs` runs each, a run written in no bytes.
    static func runsOfNoBytes(items: Int, runs: [UInt8]) -> [UInt8] {
        let table = bytes([2, 0, 0, 0, 0, 0], big(items), (0 ..< items).flatMap { _ in bytes([0, 0, 0, 1, 0, 0, 0, 0], runs) })
        let meta = bytes(big(8 + table.count), Array("iloc".utf8), table)
        return bytes(atom("ftyp", Array("avif".utf8) + [0, 0, 0, 0]), big(12 + meta.count), Array("meta".utf8), [0, 0, 0, 0], meta)
    }

    /// A JPEG whose scan is `scan` bytes long: a walk of at least that many steps.
    static func longScan(_ scan: Int) -> [UInt8] {
        bytes([0xFF, 0xD8, 0xFF, 0xDA, 0, 2], [UInt8](repeating: 0x11, count: scan), [0xFF, 0xD9])
    }

    /// Bytes written to cost more than their length cost no more: a walk takes at most
    /// ``ImageKind/mostSteps(_:)`` steps, a number the file's length sets, and each of these is
    /// refused well inside it, where its lie is met. Counted in steps, never in time. (Before
    /// their fixes the first ended the process in an overflow, the second read its list once a
    /// field and the last turned 65,535 times an item.)
    @Test func bytesThatLieCostNoMoreThanTheirLength() {
        #expect(ImageKind.of(Self.stripPastANumber) == .tiff && ImageKind.tiff.walk(Self.stripPastANumber) == (false, 12))
        for (fields, size) in [(200, 65536), (65535, 1 << 20)] {
            let walk = ImageKind.tiff.walk(Self.oneListNamedByEveryField(fields: fields, size: size))
            #expect(!walk.whole && walk.steps < 16, "\(walk.steps) steps for \(fields) fields naming one list of \(size) bytes")
        }
        let empty: [UInt8] = [0x49, 0x49, 0x2A, 0, 8, 0, 0, 0, 0, 0, 8, 0, 0, 0], around = ImageKind.tiff.walk(empty)
        #expect(!around.whole && around.steps <= empty.count, "a directory of no fields that names itself took \(around.steps) steps")
        for strips in [0, 1000, 2000] {
            let ring = Self.aRingWithItsStrips(strips), walk = ImageKind.tiff.walk(ring)
            #expect(!walk.whole && walk.steps <= ring.count, "a ring of \(ring.count) bytes took \(walk.steps) steps")
        }
        for items in [1, 1000] {
            let spun = Self.runsOfNoBytes(items: items, runs: [0xFF, 0xFF]), once = Self.runsOfNoBytes(items: items, runs: [0, 1])
            let refused = ImageKind.avif.walk(spun)
            #expect(ImageKind.of(spun) == .avif && !refused.whole && refused.steps < 32, "\(refused.steps) steps for \(items) items of 65,535 runs in no bytes")
            let walk = ImageKind.avif.walk(once)
            #expect(walk.whole && walk.steps <= once.count, "\(items) items of one run in no bytes took \(walk.steps) steps")
        }
        for (kind, whole) in Self.wholes {
            let walk = kind.walk(whole)
            #expect(walk.whole && walk.steps <= ImageKind.mostSteps(whole.count), "a whole \(kind) took \(walk.steps) steps")
        }
    }

    /// The budget is kept whatever a walk would do: one step past it the bytes are not whole.
    @Test func aWalkEndsWhereItsStepsDo() {
        let scan = Self.longScan(20000)
        let whole = ImageKind.jpeg.walk(scan)
        #expect(whole.whole && whole.steps > 20000 && whole.steps <= ImageKind.mostSteps(scan.count))
        #expect(ImageKind.jpeg.walk(scan, most: whole.steps) == whole)
        #expect(ImageKind.jpeg.walk(scan, most: whole.steps - 1) == (false, whole.steps))
        #expect(ImageKind.jpeg.walk(scan, most: 100) == (false, 101))
    }

    /// A walk whose task is cancelled (its tab closed) ends at its next asking, not at its file's end.
    @Test func aCancelledWalkEnds() async {
        let scan = Self.longScan(20000)
        var asked = 0
        let stopped = ImageKind.jpeg.walk(scan) {
            asked += 1
            return asked == 2
        }
        #expect(stopped == (false, 2 * Lengths.asksAfter) && asked == 2)
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return ImageKind.jpeg.walk(scan)
        }.value
        #expect(cancelled == (false, Lengths.asksAfter))
    }

    /// The reviewer's fuzz, the same every run: 500 files made from each whole file here by a
    /// seeded generator (bytes changed, lengths set to the numbers that lie best, cuts, bytes
    /// added), 5,000 in all. None ends the process and none takes a step past its budget.
    @Test func noMangledFileTrapsOrCostsMoreThanItsLength() {
        var seed: UInt64 = 0x5A11_F11E
        func next(_ under: Int) -> Int {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var mixed = seed
            mixed = (mixed ^ mixed >> 30) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ mixed >> 27) &* 0x94D0_49BB_1331_11EB
            return Int((mixed ^ mixed >> 31) % UInt64(under))
        }
        let liars: [[UInt8]] = [[0, 0, 0, 0], [0xFF, 0xFF, 0xFF, 0xFF], [0xFF, 0xFF, 0xFF, 0x7F], [0x7F, 0xFF, 0xFF, 0xFF], [0, 0, 0, 1], [1, 0, 0, 0], [0, 0, 0, 8], [8, 0, 0, 0]]
        var walks = 0
        for (kind, whole) in Self.wholes {
            for _ in 0 ..< 500 {
                var mangled = whole
                for _ in 0 ... next(3) {
                    let at = decided(kind) + next(mangled.count - decided(kind))
                    switch next(5) {
                    case 0: mangled[at] = UInt8(next(256))
                    case 1: mangled.replaceSubrange(at ..< min(at + 4, mangled.count), with: liars[next(liars.count)])
                    case 2: mangled.replaceSubrange(at ..< min(at + 8, mangled.count), with: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F])
                    case 3: mangled.removeSubrange(at...)
                    default: mangled += (0 ..< next(64)).map { _ in UInt8(next(256)) }
                    }
                    if mangled.count <= decided(kind) { break }
                }
                let walk = kind.walk(mangled)
                #expect(walk.steps <= ImageKind.mostSteps(mangled.count), "\(kind) \(mangled) took \(walk.steps) steps")
                walks += 1
            }
        }
        #expect(walks == 5000)
    }

    /// How many of a kind's first bytes the fuzz leaves alone, so what it makes is still that kind.
    private func decided(_ kind: ImageKind) -> Int {
        kind == .avif || kind == .heif || kind == .webp ? ImageKind.decidedBy : 4
    }
}
