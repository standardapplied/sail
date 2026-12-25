import Foundation
import SailAPI

/// How an artifact's bytes may be shown, decided from what the bytes are and never from what the publisher says alone: the `kind`,
/// `mime_type` and file name of an artifact are whoever published it's words (`ArtifactStore.publish`), so an agent can call a page a
/// PDF. Every one of the three and a sniff of the first bytes is read, and the most restrictive wins (``decide(filename:mime:head:size:)``):
///
/// - **Refused** (Share only, behind a confirmation, never previewed): anything that names or sniffs as a type a phone would act on or
///   that holds other files: a configuration profile, an app, a shortcut, a pass, a 3D scene, a web archive, a calendar or a contact
///   card, any archive, any program (``Refused``).
/// - **A page** (``SafePage`` on the phone: no script, nothing fetched): anything that names or sniffs as HTML, XHTML or SVG, its markup
///   found in its first bytes whatever signature they open with (a PDF or a PNG with a page in it is a page), at most ``pageLimit``
///   bytes; a larger one is Share only.
/// - **Quick Look**, only where the sniffed signature is on the allow-list and the published name's extension is one of that
///   signature's own: PDF, PNG, JPEG, GIF, WebP, and Word, Excel and PowerPoint files (a ZIP whose first entry is
///   `[Content_Types].xml`). These render in Apple's decoders one tap away from content an agent chose, so the list is kept to what
///   agents make; HEIC, legacy Office (OLE) and iWork are left out. The file Quick Look is handed is named with the sniffed type's own
///   extension, decided here with the viewer from one snapshot, so the two cannot disagree.
/// - **Words**: anything else whose first bytes are UTF-8 text with no NUL.
/// - **Share only**: the rest.
public enum ArtifactViewer: Equatable, Sendable {
    case quickLook
    case page
    case text
    case shareOnly
    case refused(Refused)

    /// A kind of file the app never opens, said in plain words where a person shares it.
    public enum Refused: String, Equatable, Sendable, CaseIterable {
        case profile, workflow, app, program, archive, calendar, contact, pass, scene, webArchive, appData
    }

    /// What a file's bytes decide: how it may be shown, and the extension the app names it with; nil keeps the published name (made
    /// safe), which only Share reads.
    public struct Decision: Equatable, Sendable {
        public let viewer: ArtifactViewer
        public let fileExtension: String?
    }

    /// The most bytes drawn as a page.
    public static let pageLimit = 5_000_000
    /// How many of the first bytes are sniffed.
    public static let sniffed = 4096

    static let refusedExtensions: [String: Refused] = [
        "mobileconfig": .profile, "mobileprovision": .profile, "shortcut": .workflow, "wflow": .workflow, "ipa": .app, "app": .app, "apk": .app,
        "aab": .app, "pkg": .app, "mpkg": .app, "dmg": .app, "exe": .program, "msi": .program, "dll": .program, "so": .program, "dylib": .program,
        "command": .program, "bat": .program, "cmd": .program, "scr": .program, "jar": .program, "deb": .program, "rpm": .program, "zip": .archive,
        "gz": .archive, "tgz": .archive, "tar": .archive, "bz2": .archive, "xz": .archive, "7z": .archive, "rar": .archive, "iso": .archive,
        "img": .archive, "ics": .calendar, "ical": .calendar, "vcf": .contact, "vcard": .contact, "pkpass": .pass, "pkpasses": .pass, "usdz": .scene,
        "usda": .scene, "usdc": .scene, "reality": .scene, "rcproject": .scene, "webarchive": .webArchive, "plist": .appData, "car": .appData,
    ]
    static let refusedMimes: [(String, Refused)] = [
        ("application/x-apple-aspen-config", .profile), ("application/vnd.apple.pkpass", .pass), ("model/vnd.usdz", .scene),
        ("model/vnd.reality", .scene), ("application/x-webarchive", .webArchive), ("text/calendar", .calendar), ("text/vcard", .contact),
        ("text/x-vcard", .contact), ("application/zip", .archive), ("application/x-zip", .archive), ("application/gzip", .archive),
        ("application/x-tar", .archive), ("application/x-7z-compressed", .archive), ("application/vnd.rar", .archive),
        ("application/x-apple-diskimage", .app), ("application/vnd.android.package-archive", .app), ("application/x-msdownload", .program),
        ("application/x-executable", .program), ("application/x-mach-binary", .program), ("application/java-archive", .program),
        ("application/x-bplist", .appData),
    ]
    static let markupExtensions: Set<String> = ["html", "htm", "xhtml", "xht", "shtml", "svg", "svgz", "mht", "mhtml"]
    static let markupMimes = ["text/html", "application/xhtml", "image/svg", "multipart/related", "message/rfc822"]
    /// The extensions of words a text file keeps when it is shared: plain words, data and code, none of which any viewer of the app's
    /// or the system's runs or draws as markup by its name. Only ``SafePage`` and Quick Look read a file by its name, and neither is
    /// handed a text file, so keeping these changes nothing but what Files or AirDrop call it.
    public static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "csv", "tsv", "json", "yaml", "yml", "toml", "ini", "conf", "cfg", "log", "diff", "patch", "sql",
        "swift", "py", "ts", "tsx", "js", "jsx", "rs", "go", "sh", "css", "c", "cpp", "h", "hpp", "m", "java", "kt", "rb", "php", "cs", "env",
    ]

    /// What the bytes' signature says they are.
    enum Sniffed: Equatable, CaseIterable {
        case pdf, png, jpeg, gif, webp, office, markup, archive, program, appData, text, unknown
    }

    /// The Quick Look types: each signature's own extensions, the first the one a file is named with.
    static let quickLookExtensions: [Sniffed: [String]] = [
        .pdf: ["pdf"], .png: ["png"], .jpeg: ["jpg", "jpeg"], .gif: ["gif"], .webp: ["webp"], .office: ["docx", "xlsx", "pptx"],
    ]

    /// How an artifact named `filename`, said to be `mime`, whose first bytes are `head` and whole is `size` bytes, may be shown, and
    /// what the app names its file.
    public static func decide(filename: String, mime: String, head: [UInt8], size: Int) -> Decision {
        let ext = extensionOf(filename)
        let media = mime.lowercased()
        let sniffed = sniff(head)
        if let refused = refusedExtensions[ext] ?? refusedMimes.first(where: { media.hasPrefix($0.0) })?.1 ?? refusal(of: sniffed) {
            return Decision(viewer: .refused(refused), fileExtension: nil)
        }
        let svg = ["svg", "svgz"].contains(ext) || media.hasPrefix("image/svg") || head.prefix(1024).containsWord("<svg")
        if markupExtensions.contains(ext) || markupMimes.contains(where: media.hasPrefix) || sniffed == .markup || isMarkup(head) {
            return Decision(viewer: size <= pageLimit ? .page : .shareOnly, fileExtension: svg ? "svg" : "html")
        }
        if let own = quickLookExtensions[sniffed] {
            guard own.contains(ext) else { return Decision(viewer: .shareOnly, fileExtension: nil) }
            return Decision(viewer: .quickLook, fileExtension: sniffed == .office ? ext : own[0])
        }
        guard sniffed == .text else { return Decision(viewer: .shareOnly, fileExtension: nil) }
        return Decision(viewer: .text, fileExtension: textExtensions.contains(ext) ? ext : "txt")
    }

    /// The viewer alone (``decide(filename:mime:head:size:)``).
    public static func choose(filename: String, mime: String, head: [UInt8], size: Int) -> ArtifactViewer {
        decide(filename: filename, mime: mime, head: head, size: size).viewer
    }

    private static func refusal(of sniffed: Sniffed) -> Refused? {
        switch sniffed {
        case .archive: .archive
        case .program: .program
        case .appData: .appData
        default: nil
        }
    }

    /// Signatures of what is never previewed: ZIP that is not Office, gzip, 7-Zip, RAR, xz; a binary property list (a web archive, a
    /// shortcut); Windows, ELF and Mach-O programs, a Java class or a universal binary.
    static let refusedMagic: [([UInt8], Sniffed)] = [
        ([0x50, 0x4B, 0x03, 0x04], .archive), ([0x50, 0x4B, 0x05, 0x06], .archive), ([0x1F, 0x8B], .archive), ([0x37, 0x7A, 0xBC, 0xAF], .archive),
        ([0x52, 0x61, 0x72, 0x21], .archive), ([0xFD, 0x37, 0x7A, 0x58], .archive), (Array("bplist".utf8), .appData), ([0x4D, 0x5A], .program),
        ([0x7F, 0x45, 0x4C, 0x46], .program), ([0xCF, 0xFA, 0xED, 0xFE], .program), ([0xCE, 0xFA, 0xED, 0xFE], .program),
        ([0xFE, 0xED, 0xFA, 0xCE], .program), ([0xFE, 0xED, 0xFA, 0xCF], .program), ([0xCA, 0xFE, 0xBA, 0xBE], .program),
    ]

    static func sniff(_ head: [UInt8]) -> Sniffed {
        if head.starts(with: Array("%PDF-".utf8)) { return .pdf }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if head.starts(with: Array("GIF87a".utf8)) || head.starts(with: Array("GIF89a".utf8)) { return .gif }
        if head.count >= 12, head.starts(with: Array("RIFF".utf8)), Array(head[8 ..< 12]) == Array("WEBP".utf8) { return .webp }
        if isOffice(head) { return .office }
        if let refused = refusedMagic.first(where: { head.starts(with: $0.0) }) { return refused.1 }
        guard isText(head) else { return .unknown }
        return isMarkup(head) ? .markup : .text
    }

    /// A ZIP whose first entry is `[Content_Types].xml`, as Word, Excel and PowerPoint write theirs.
    private static func isOffice(_ head: [UInt8]) -> Bool {
        guard head.count >= 30, head.starts(with: [0x50, 0x4B, 0x03, 0x04]) else { return false }
        let length = Int(head[26]) | Int(head[27]) << 8
        guard head.count >= 30 + length else { return false }
        return Array(head[30 ..< 30 + length]) == Array("[Content_Types].xml".utf8)
    }

    /// Bytes that a browser would take as markup: an HTML, XHTML or SVG document opening, a script, or any of them within the first
    /// bytes, in whatever case, whatever comes before them.
    static func isMarkup(_ head: [UInt8]) -> Bool {
        let words = head.prefix(1024)
        return ["<!doctype html", "<html", "<head", "<body", "<script", "<svg", "<iframe", "<object", "<embed", "<meta", "<?xml-stylesheet", "xmlns=\"http://www.w3.org/1999/xhtml\"", "xmlns=\"http://www.w3.org/2000/svg\""]
            .contains { words.containsWord($0) }
    }

    /// UTF-8 with no NUL (an incomplete character cut at the end of the sniffed bytes allowed).
    private static func isText(_ head: [UInt8]) -> Bool {
        guard !head.contains(0) else { return false }
        for cut in 0 ... min(3, head.count) where head.suffix(cut).allSatisfy({ $0 >= 0x80 }) && String(validating: head.dropLast(cut), as: UTF8.self) != nil {
            return true
        }
        return false
    }

    static func extensionOf(_ filename: String) -> String {
        guard let dot = filename.lastIndex(of: ".") else { return "" }
        return filename[filename.index(after: dot)...].lowercased()
    }
}

extension Collection<UInt8> {
    /// Whether `word` (ASCII, lowercase) is in these bytes, in any case.
    func containsWord(_ word: String) -> Bool {
        let wanted = Array(word.utf8)
        let lowered = map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }
        guard lowered.count >= wanted.count else { return false }
        return (0 ... lowered.count - wanted.count).contains { Array(lowered[$0 ..< $0 + wanted.count]) == wanted }
    }
}
