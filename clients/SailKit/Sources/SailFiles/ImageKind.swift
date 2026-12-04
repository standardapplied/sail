/// The kinds of image a file pane draws, each told by the file's first bytes and never by its name:
/// a `.png` holding anything else is not a PNG. SVG is text, and stays text.
public enum ImageKind: String, CaseIterable, Equatable, Sendable {
    case png = "PNG", jpeg = "JPEG", gif = "GIF", webp = "WebP", avif = "AVIF", heif = "HEIF", tiff = "TIFF", bmp = "BMP", ico = "ICO"

    /// The most pixels an image may say it has and still be drawn: past it nothing is decoded, since
    /// a decoder may need every one of them in memory however small the picture shown.
    public static let mostPixels: Int64 = 128_000_000

    /// The largest image file read: past it nothing more is asked for, and the pane says so.
    public static let mostBytes: Int64 = 64 * 1024 * 1024

    /// How many leading bytes tell the kind.
    static let decidedBy = 12

    /// The kind `bytes` begin as, nil for anything else. "BM" alone begins too much: a bitmap is
    /// told by the four reserved bytes after its size being zero as well.
    public static func of(_ bytes: some Collection<UInt8>) -> ImageKind? {
        let head = Array(bytes.prefix(decidedBy))
        if let marked = marks.first(where: { head.starts(with: $0.0) })?.1 { return marked }
        guard head.count == decidedBy else { return nil }
        let start = String(decoding: head[..<4], as: UTF8.self), box = String(decoding: head[4 ..< 8], as: UTF8.self), brand = String(decoding: head[8...], as: UTF8.self)
        if start == "RIFF", brand == "WEBP" { return .webp }
        if box == "ftyp", ["avif", "avis"].contains(brand) { return .avif }
        if box == "ftyp", heifBrands.contains(brand) { return .heif }
        if head.starts(with: Array("BM".utf8)), head[6 ..< 10].allSatisfy({ $0 == 0 }) { return .bmp }
        return nil
    }

    private static let marks: [([UInt8], ImageKind)] = [
        ([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], .png), ([0xFF, 0xD8, 0xFF], .jpeg), (Array("GIF87a".utf8), .gif), (Array("GIF89a".utf8), .gif),
        ([0x49, 0x49, 0x2A, 0x00], .tiff), ([0x4D, 0x4D, 0x00, 0x2A], .tiff), ([0x00, 0x00, 0x01, 0x00], .ico),
    ]

    private static let heifBrands: Set<String> = ["heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs", "mif1", "msf1"]

    /// "a PNG image", as the sentence for a file that is not text names it.
    public var phrase: String {
        "\(self == .avif || self == .heif || self == .ico ? "an" : "a") \(rawValue) image"
    }

    /// Whether an image saying it is `width` by `height` pixels is drawn: both at least one, and
    /// together no more than ``mostPixels``.
    public static func fits(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        let (pixels, overflowed) = Int64(width).multipliedReportingOverflow(by: Int64(height))
        return !overflowed && pixels <= mostPixels
    }

    /// The sentence for an image saying it has more pixels than are drawn.
    public static func overTheCeiling(_ name: String, width: Int, height: Int) -> String {
        "\(name) is \(width) × \(height) pixels. Sail shows images up to \(mostPixels / 1_000_000) megapixels."
    }

    /// The sentence for an image file of more bytes than are read: `size` as the folder listed it,
    /// which a file that grew since is past without saying by how much.
    public static func overTheBytes(_ name: String, _ size: Int64) -> String {
        "\(name) is \(size > mostBytes ? OpenFile.amount(size) : "now over \(OpenFile.amount(mostBytes))"). Sail shows images up to \(OpenFile.amount(mostBytes))."
    }

    /// Whether `bytes` hold a file of this kind to its end. A system decoder draws what it has of a
    /// file cut short and calls it complete, so the pane asks the format itself: a PNG has its IEND,
    /// a JPEG its end mark, a GIF its trailer, and every length, box, table and strip the others
    /// name lies inside the bytes. A picture is then all of its file or none of it.
    public func holdsWhole(_ bytes: [UInt8]) -> Bool {
        walk(bytes).whole
    }

    /// The most steps a walk of `count` bytes takes: past them the bytes are not whole, whatever
    /// they say, so no file costs more than its own length to refuse.
    static func mostSteps(_ count: Int) -> Int {
        4 * count + 16
    }

    /// ``holdsWhole(_:)`` and the steps it took: one for every number read and every byte of a
    /// scan passed, never more than `most`. `stopped` is asked every ``Lengths/asksAfter`` steps,
    /// and a walk it stops answers not whole: the task that asked was cancelled, its tab closed.
    func walk(_ bytes: [UInt8], most: Int? = nil, stopped: () -> Bool = { Task.isCancelled }) -> (whole: Bool, steps: Int) {
        withoutActuallyEscaping(stopped) { stopped in
            bytes.withUnsafeBufferPointer { all in
                var file = Lengths(bytes: all, most: most ?? Self.mostSteps(all.count), stopped: stopped)
                let whole = switch self {
                case .png: file.png()
                case .jpeg: file.jpeg()
                case .gif: file.gif()
                case .webp: file.int(4, 4, little: true).flatMap { file.end(8, $0) } != nil
                case .avif, .heif: file.boxes()
                case .tiff: file.tiff()
                case .bmp: file.int(2, 4, little: true).map { (1 ... all.count).contains($0) } ?? false
                case .ico: file.ico()
                }
                return (whole && !file.ended, file.steps)
            }
        }
    }

    /// "PNG · 1920 × 1080 · 412 KB": the quiet line over a drawn image.
    public func line(width: Int, height: Int, bytes: Int64) -> String {
        "\(rawValue) · \(width) × \(height) · \(OpenFile.amount(bytes))"
    }
}

/// A file's bytes walked by the lengths its format writes. Every read is inside the bytes or nil;
/// every number a file writes is added or multiplied only where an overflow is a refusal
/// (``end(_:_:)``), a place already inside the bytes moving on by a constant aside; and every turn
/// of every loop reads a number or passes a byte, each one step of a budget the file's length
/// sets. So bytes that lie cost no more than their own length, and none of them traps.
struct Lengths {
    /// How many steps pass between two askings of whether the walk was stopped.
    static let asksAfter = 4096

    let bytes: UnsafeBufferPointer<UInt8>
    let most: Int
    let stopped: () -> Bool
    private(set) var steps = 0
    /// Out of steps, or stopped: every read from here is nil and the walk's answer is no.
    private(set) var ended = false

    init(bytes: UnsafeBufferPointer<UInt8>, most: Int, stopped: @escaping () -> Bool) {
        (self.bytes, self.most, self.stopped) = (bytes, most, stopped)
    }

    private mutating func step() -> Bool {
        guard !ended else { return false }
        steps += 1
        if steps > most || steps % Self.asksAfter == 0 && stopped() { ended = true }
        return !ended
    }

    /// The whole number `width` bytes long at `at`, nil when any of it is past the end.
    mutating func int(_ at: Int, _ width: Int, little: Bool = false) -> Int? {
        guard step(), at >= 0, width <= bytes.count, at <= bytes.count - width else { return nil }
        return (0 ..< width).reduce(0) { $0 << 8 | Int(bytes[at + (little ? width - 1 - $1 : $1)]) }
    }

    /// Where `length` bytes from `at` end, nil when that is past the bytes, when either is under
    /// zero, or when their sum is more than a number holds.
    func end(_ at: Int, _ length: Int) -> Int? {
        let (end, overflowed) = at.addingReportingOverflow(length)
        return at >= 0 && length >= 0 && !overflowed && end <= bytes.count ? end : nil
    }

    private mutating func word(_ at: Int) -> String? {
        int(at, 4).map { _ in String(decoding: bytes[at ..< at + 4], as: UTF8.self) }
    }

    /// Chunks, each a length, a name, its bytes and a check, as far as the one named IEND.
    mutating func png() -> Bool {
        var at = 8
        while let length = int(at, 4), let next = end(at + 12, length) {
            if word(at + 4) == "IEND" { return true }
            at = next
        }
        return false
    }

    /// Segments as far as the end mark. A scan's own bytes carry no length: they run to the next
    /// mark that is neither a stuffed zero nor a restart.
    mutating func jpeg() -> Bool {
        var at = 2
        while let mark = int(at, 2), mark >> 8 == 0xFF {
            let kind = mark & 0xFF
            if kind == 0xD9 { return true }
            if kind == 0xFF {
                at += 1
                continue
            }
            guard let length = int(at + 2, 2), length >= 2, let next = end(at + 2, length) else { return false }
            at = next
            guard kind == 0xDA else { continue }
            while at + 1 < bytes.count, bytes[at] != 0xFF || bytes[at + 1] == 0 || 0xD0 ... 0xD7 ~= bytes[at + 1], step() { at += 1 }
        }
        return false
    }

    /// Images and extensions, each ending in a run of counted blocks, as far as the trailer.
    mutating func gif() -> Bool {
        func table(_ flags: Int) -> Int {
            flags & 0x80 == 0 ? 0 : 3 << (flags & 7 + 1)
        }
        guard let flags = int(10, 1), var at = end(13, table(flags)) else { return false }
        while let block = int(at, 1) {
            switch block {
            case 0x3B: return true
            case 0x21: at += 2
            case 0x2C:
                guard let local = int(at + 9, 1), let blocks = end(at + 11, table(local)) else { return false }
                at = blocks
            default: return false
            }
            while let size = int(at, 1) {
                guard let next = end(at + 1, size) else { return false }
                at = next
                if size == 0 { break }
            }
        }
        return false
    }

    /// Boxes, each its own length, that end where the bytes do; a length of 1 is written in eight
    /// bytes after the name, sixteen in all before the box holds anything, and a length of 0 runs
    /// to the file's end. And what its table of items places in the file is there.
    mutating func boxes() -> Bool {
        var at = 0
        guard !bytes.isEmpty else { return false }
        while at < bytes.count {
            guard var size = int(at, 4) else { return false }
            var least = 8
            if size == 0 { break }
            if size == 1 { (size, least) = (int(at + 8, 8) ?? 0, 16) }
            guard size >= least, let next = end(at, size) else { return false }
            at = next
        }
        return items()
    }

    /// Where the contents of the box named `name` lie, among the boxes from `from` to `to`.
    private mutating func box(_ name: String, from: Int, to: Int) -> Range<Int>? {
        var at = from
        while let size = int(at, 4), size >= 8, let next = end(at, size), next <= to {
            if word(at + 4) == name { return at + 8 ..< next }
            at = next
        }
        return nil
    }

    /// Every run of bytes the item table (`iloc`) places in the file lies inside it: a file cut
    /// between two boxes keeps its table and has lost its pictures, which a decoder then draws
    /// blank. A file with no such table is left to the decoder. A table may write its runs in no
    /// bytes at all (the one run of an item that is all of its file): more than one such run an
    /// item says nothing more, and would be counted for nothing, so it is refused.
    private mutating func items() -> Bool {
        guard let meta = box("meta", from: 0, to: bytes.count), let table = box("iloc", from: meta.lowerBound + 4, to: meta.upperBound) else { return true }
        var at = table.lowerBound
        guard let version = int(at, 1), let sizes = int(at + 4, 2) else { return false }
        let offsetSize = sizes >> 12, lengthSize = sizes >> 8 & 15, baseSize = sizes >> 4 & 15, indexSize = version > 0 ? sizes & 15 : 0, wide = version < 2 ? 2 : 4
        let run = indexSize + offsetSize + lengthSize
        guard let count = int(at + 6, wide) else { return false }
        at += 6 + wide
        for _ in 0 ..< count {
            at += wide
            var inFile = true
            if version > 0 {
                guard let method = int(at, 2) else { return false }
                inFile = method & 15 == 0
                at += 2
            }
            guard let base = int(at + 2, baseSize), let runs = int(at + 2 + baseSize, 2), run > 0 || runs <= 1 else { return false }
            at += 4 + baseSize
            for _ in 0 ..< runs {
                guard let offset = int(at + indexSize, offsetSize), let length = int(at + indexSize + offsetSize, lengthSize) else { return false }
                at += run
                guard !inFile || end(base, offset).flatMap({ end($0, length) }) != nil else { return false }
            }
        }
        return true
    }

    /// Every image the directory lists lies inside the bytes.
    mutating func ico() -> Bool {
        guard let images = int(4, 2, little: true), images > 0 else { return false }
        var entry = 6
        for _ in 0 ..< images {
            guard let size = int(entry + 8, 4, little: true), let offset = int(entry + 12, 4, little: true), end(offset, size) != nil else { return false }
            entry += 16
        }
        return true
    }

    /// Every directory, every value a field keeps outside itself and every strip or tile of pixels
    /// lies inside the bytes: a writer may put its directory before or after its pixels, so a cut
    /// can take either. A whole file holds each directory, each field and each list of strips
    /// once, so their lengths are summed as they are met and a sum past the file's own length is
    /// refused there, before a list is read: directories that name each other in a ring, or
    /// fields that each name the same long list, are walked no further than that. A list is read
    /// where it lies, once a directory, and never copied.
    mutating func tiff() -> Bool {
        let little = bytes.first == 0x49, widths = [1, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8]
        var directory = int(4, 4, little: little), walked = 0
        while let at = directory, at != 0 {
            walked += 6
            guard walked <= bytes.count, let fields = int(at, 2, little: little) else { return false }
            var entry = at + 2, places: (at: Int, width: Int, many: Int)?, lengths: (at: Int, width: Int, many: Int)?
            for _ in 0 ..< fields {
                guard let tag = int(entry, 2, little: little), let type = int(entry + 2, 2, little: little), let many = int(entry + 4, 4, little: little) else { return false }
                let width = type < widths.count ? widths[type] : 1, (size, overflowed) = many.multipliedReportingOverflow(by: width)
                guard !overflowed, let value = size > 4 ? int(entry + 8, 4, little: little) : entry + 8, end(value, size) != nil else { return false }
                (entry, walked) = (entry + 12, walked + 12)
                guard [273, 279, 324, 325].contains(tag) else { continue }
                if size > 4 { walked += size }
                guard walked <= bytes.count else { return false }
                if tag == 273 || tag == 324 { places = (value, width, many) } else { lengths = (value, width, many) }
            }
            if var places, var lengths {
                for _ in 0 ..< min(places.many, lengths.many) {
                    guard let place = int(places.at, places.width, little: little), let length = int(lengths.at, lengths.width, little: little), end(place, length) != nil else { return false }
                    (places.at, lengths.at) = (places.at + places.width, lengths.at + lengths.width)
                }
            }
            directory = int(entry, 4, little: little)
        }
        return directory == 0 && walked > 0
    }
}
