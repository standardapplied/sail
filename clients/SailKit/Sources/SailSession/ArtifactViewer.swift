import Foundation
import SailAPI

/// How an artifact's bytes may be shown, decided from what the bytes are and never from what the publisher says alone: the `kind`,
/// `mime_type` and file name of an artifact are whoever published it's words (`ArtifactStore.publish`), so an agent can call a page a
/// PDF. Every one of the three and a sniff of the first bytes is read, and the most restrictive wins:
///
/// - **Refused** (Share only, never previewed): anything that names or sniffs as a type a phone would act on or that holds other
///   files: a configuration profile, an app, a shortcut, a pass, a 3D scene, a web archive, a calendar or a contact card, any archive,
///   any program (``refused``, ``refusedMagic``).
/// - **A page** (``SafePage`` on the phone: no script, nothing fetched): anything that names or sniffs as HTML, XHTML or SVG, at most
///   ``pageLimit`` bytes; a larger one is Share only.
/// - **Quick Look**, only where the sniffed signature is on the allow-list and the published file name's extension is one of that
///   signature's own: PDF (`%PDF-`), PNG, JPEG, GIF, WebP, HEIC, and Word, Excel and PowerPoint files (a ZIP whose first entry is
///   `[Content_Types].xml`, as Office writes them). Legacy Office (OLE) and iWork files cannot be told from what they hold by their
///   first bytes and are Share only. The file Quick Look is handed is named by the app from the sniffed type (``fileExtension``).
/// - **Words**: anything else whose first bytes are UTF-8 text with no NUL.
/// - **Share only**: the rest.
public enum ArtifactViewer: Equatable, Sendable {
    case quickLook
    case page
    case text
    case shareOnly

    /// The most bytes drawn as a page.
    public static let pageLimit = 5_000_000
    /// How many of the first bytes are sniffed.
    public static let sniffed = 4096

    /// Extensions and media types never previewed, whatever the bytes sniff as.
    public static let refused: Set<String> = [
        "mobileconfig", "mobileprovision", "ipa", "app", "shortcut", "wflow", "pkpass", "pkpasses", "usdz", "usda", "usdc", "reality", "rcproject",
        "webarchive", "ics", "ical", "vcf", "vcard", "zip", "gz", "tgz", "tar", "bz2", "xz", "7z", "rar", "dmg", "pkg", "mpkg", "apk", "aab",
        "exe", "msi", "dll", "so", "dylib", "jar", "deb", "rpm", "iso", "img", "command", "bat", "cmd", "scr", "car", "plist",
    ]
    static let refusedMimes: [String] = [
        "application/x-apple-aspen-config", "application/vnd.apple.pkpass", "model/vnd.usdz", "model/vnd.reality", "application/x-webarchive",
        "text/calendar", "text/vcard", "text/x-vcard", "application/zip", "application/x-zip", "application/gzip", "application/x-tar",
        "application/x-7z-compressed", "application/vnd.rar", "application/x-apple-diskimage", "application/vnd.android.package-archive",
        "application/x-msdownload", "application/x-executable", "application/x-mach-binary", "application/java-archive", "application/x-bplist",
    ]
    static let markupExtensions: Set<String> = ["html", "htm", "xhtml", "xht", "shtml", "svg", "svgz", "mht", "mhtml"]
    static let markupMimes = ["text/html", "application/xhtml", "image/svg", "multipart/related", "message/rfc822"]

    /// What the bytes' signature says they are.
    enum Sniffed: Equatable {
        case pdf, png, jpeg, gif, webp, heic, office, markup, refused, text, unknown
    }

    /// The viewer for an artifact named `filename`, said to be `mime`, whose first bytes are `head` and whole is `size` bytes.
    public static func choose(filename: String, mime: String, head: [UInt8], size: Int) -> ArtifactViewer {
        let ext = extensionOf(filename)
        let media = mime.lowercased()
        let sniffed = sniff(head)
        if refused.contains(ext) || refusedMimes.contains(where: media.hasPrefix) || sniffed == .refused { return .shareOnly }
        if markupExtensions.contains(ext) || markupMimes.contains(where: media.hasPrefix) || sniffed == .markup {
            return size <= pageLimit ? .page : .shareOnly
        }
        if let allowed = quickLookExtensions[sniffed] { return allowed.contains(ext) ? .quickLook : .shareOnly }
        return sniffed == .text ? .text : .shareOnly
    }

    /// The extension the app names a file Quick Look is handed by, from what its bytes sniff as; nil for one no viewer of the app's
    /// reads by its name.
    public static func fileExtension(filename: String, head: [UInt8]) -> String? {
        switch sniff(head) {
        case .pdf: "pdf"
        case .png: "png"
        case .jpeg: "jpg"
        case .gif: "gif"
        case .webp: "webp"
        case .heic: "heic"
        case .office: ["docx", "xlsx", "pptx"].contains(extensionOf(filename)) ? extensionOf(filename) : nil
        case .markup: head.prefix(512).containsWord("<svg") ? "svg" : "html"
        case .text: "txt"
        case .refused, .unknown: nil
        }
    }

    static let quickLookExtensions: [Sniffed: Set<String>] = [
        .pdf: ["pdf"], .png: ["png"], .jpeg: ["jpg", "jpeg"], .gif: ["gif"], .webp: ["webp"], .heic: ["heic", "heif"], .office: ["docx", "xlsx", "pptx"],
    ]

    /// Signatures of what is never previewed: ZIP that is not Office, gzip, 7-Zip, RAR, xz, a binary property list (a web archive, a
    /// shortcut), Windows, ELF and Mach-O programs, a Java class or a universal binary.
    static let refusedMagic: [[UInt8]] = [
        [0x50, 0x4B, 0x03, 0x04], [0x50, 0x4B, 0x05, 0x06], [0x1F, 0x8B], [0x37, 0x7A, 0xBC, 0xAF], [0x52, 0x61, 0x72, 0x21], [0xFD, 0x37, 0x7A, 0x58],
        Array("bplist".utf8), [0x4D, 0x5A], [0x7F, 0x45, 0x4C, 0x46], [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCE],
        [0xFE, 0xED, 0xFA, 0xCF], [0xCA, 0xFE, 0xBA, 0xBE], [0xD0, 0xCF, 0x11, 0xE0],
    ]

    static func sniff(_ head: [UInt8]) -> Sniffed {
        if head.starts(with: Array("%PDF-".utf8)) { return .pdf }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if head.starts(with: Array("GIF87a".utf8)) || head.starts(with: Array("GIF89a".utf8)) { return .gif }
        if head.count >= 12, head.starts(with: Array("RIFF".utf8)), Array(head[8 ..< 12]) == Array("WEBP".utf8) { return .webp }
        if head.count >= 12, Array(head[4 ..< 8]) == Array("ftyp".utf8), ["heic", "heix", "mif1", "msf1"].contains(String(decoding: head[8 ..< 12], as: UTF8.self)) { return .heic }
        if isOffice(head) { return .office }
        if refusedMagic.contains(where: head.starts(with:)) { return .refused }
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

    /// Text that a browser would take as markup: an HTML, XHTML or SVG document opening, a script, or any of them within its first
    /// bytes, in whatever case, after a byte order mark and white space.
    private static func isMarkup(_ head: [UInt8]) -> Bool {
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
