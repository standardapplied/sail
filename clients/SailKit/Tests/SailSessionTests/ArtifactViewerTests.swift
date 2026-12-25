import Foundation
import SailAPI
@testable import SailSession
import Testing

/// How an artifact's bytes may be shown and what its file is named, decided from what they are (``ArtifactViewer``): a publisher's
/// `kind`, `mime_type` and file name are its own words, so each test lies in one of them.
@Suite struct ArtifactViewerTests {
    private static let pdf = Array("%PDF-1.7\n".utf8)
    private static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
    private static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 16]
    private static let gif = Array("GIF89a".utf8) + [1, 0]
    private static let webp = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBPVP8 ".utf8)
    private static let html = Array("<!DOCTYPE html><html><body><img src=https://tracker.example/x.png></body></html>".utf8)
    private static let svg = Array("<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\"><script>x()</script></svg>".utf8)
    private static let office: [UInt8] = [0x50, 0x4B, 0x03, 0x04] + [UInt8](repeating: 0, count: 22) + [19, 0, 0, 0] + Array("[Content_Types].xml".utf8)
    private static let zip: [UInt8] = [0x50, 0x4B, 0x03, 0x04] + [UInt8](repeating: 0, count: 22) + [5, 0, 0, 0] + Array("a.txt".utf8)
    private static let words = Array("plain words\n".utf8)
    private static let binary: [UInt8] = [0x00, 0x01, 0x02, 0xFF]

    private func decide(_ filename: String, _ mime: String, _ head: [UInt8], size: Int = 1_000) -> ArtifactViewer.Decision {
        ArtifactViewer.decide(filename: filename, mime: mime, head: head, size: size)
    }

    private func choose(_ filename: String, _ mime: String, _ head: [UInt8], size: Int = 1_000) -> ArtifactViewer {
        decide(filename, mime, head, size: size).viewer
    }

    @Test func aPageOrPictureOfMarkupIsAPageWhateverItIsCalled() {
        #expect(decide("report.pdf", "application/pdf", Self.html) == .init(viewer: .page, fileExtension: "html"), "HTML published as a PDF")
        #expect(choose("chart.png", "image/png", Self.html) == .page)
        #expect(decide("logo.svg", "image/svg+xml", Self.svg) == .init(viewer: .page, fileExtension: "svg"), "an SVG the server infers as an image")
        #expect(choose("notes.txt", "text/plain", Self.svg) == .page, "markup under a text name")
        #expect(choose("page.xhtml", "application/octet-stream", Self.words) == .page, "an XHTML name is markup whatever it holds")
        #expect(choose("plain.pdf", "text/html", Self.words) == .page, "an HTML type is markup whatever it holds")
        #expect(choose("big.html", "text/html", Self.html, size: ArtifactViewer.pageLimit + 1) == .shareOnly)
    }

    @Test func aPolyglotIsThePageItHolds() {
        #expect(choose("pack.pdf", "application/pdf", Self.pdf + Array("<html><script>x()</script>".utf8)) == .page, "a PDF with a page in it")
        #expect(choose("chart.png", "image/png", Self.png + Array("<svg onload=x()>".utf8)) == .page, "a PNG with markup in it")
        #expect(choose("page.txt", "text/plain", [0xEF, 0xBB, 0xBF] + Self.html) == .page, "after a byte order mark")
    }

    @Test func wideTextIsNeverWordsNorQuickLook() {
        let utf16: [UInt8] = [0xFF, 0xFE] + Array("<html><body>hi</body></html>".utf8).flatMap { [$0, 0] as [UInt8] }
        let utf32: [UInt8] = [0xFF, 0xFE, 0, 0] + Array("<html>".utf8).flatMap { [$0, 0, 0, 0] as [UInt8] }
        for head in [utf16, utf32] {
            #expect(choose("page.pdf", "application/pdf", head) == .shareOnly)
            #expect(choose("page.txt", "text/plain", head) == .shareOnly)
            #expect(choose("page.html", "text/plain", head) == .page, "a page name is a page, in the safe view")
        }
    }

    @Test func markupPastTheSniffedBytesIsWordsAndNeverDrawn() {
        let late = Array(String(repeating: "a", count: ArtifactViewer.sniffed).utf8) + Self.html
        #expect(decide("notes.txt", "text/plain", Array(late.prefix(ArtifactViewer.sniffed))) == .init(viewer: .text, fileExtension: "txt"))
    }

    @Test func quickLookTakesOnlyAnAllowedSignatureUnderItsOwnName() {
        #expect(decide("pack.pdf", "application/pdf", Self.pdf) == .init(viewer: .quickLook, fileExtension: "pdf"))
        #expect(decide("chart.jpeg", "image/jpeg", Self.jpeg) == .init(viewer: .quickLook, fileExtension: "jpg"))
        #expect(decide("deck.pptx", "application/octet-stream", Self.office) == .init(viewer: .quickLook, fileExtension: "pptx"))
        #expect(choose("chart.pdf", "application/pdf", Self.png) == .shareOnly, "a signature under another type's name")
        #expect(choose("photo.heic", "image/heic", Array([0, 0, 0, 24]) + Array("ftypheic".utf8)) == .shareOnly, "HEIC is off the list")
        #expect(choose("old.doc", "application/msword", [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) == .shareOnly, "legacy Office cannot be told apart")
        #expect(choose("deck.pptx", "application/octet-stream", Self.zip) == .refused(.archive), "a ZIP that is not Office")
    }

    @Test(arguments: [("profile.mobileconfig", ArtifactViewer.Refused.profile), ("app.ipa", .app), ("flow.shortcut", .workflow), ("ticket.pkpass", .pass),
                      ("scene.usdz", .scene), ("scene.reality", .scene), ("page.webarchive", .webArchive), ("bundle.zip", .archive), ("tool.exe", .program),
                      ("lib.dylib", .program), ("invite.ics", .calendar), ("card.vcf", .contact), ("disk.dmg", .app)])
    func aRiskyTypeIsNeverPreviewedAndKeepsItsNameForShare(filename: String, refused: ArtifactViewer.Refused) {
        #expect(decide(filename, "application/octet-stream", Self.words) == .init(viewer: .refused(refused), fileExtension: nil))
        #expect(choose(filename, "application/pdf", Self.pdf) == .refused(refused), "\(filename) refused even with PDF bytes")
        #expect(choose(filename, "text/html", Self.html) == .refused(refused), "\(filename) refused even as a page")
    }

    @Test func riskyTypesAndSignaturesAreRefusedWhateverTheyAreCalled() {
        #expect(choose("readme.txt", "application/x-apple-aspen-config", Self.words) == .refused(.profile))
        #expect(choose("readme.txt", "text/plain", Self.zip) == .refused(.archive))
        #expect(choose("readme.txt", "text/plain", Array("bplist00".utf8)) == .refused(.appData), "a binary property list (a web archive, a shortcut)")
        #expect(choose("run.txt", "text/plain", [0x7F, 0x45, 0x4C, 0x46, 2, 1]) == .refused(.program))
        #expect(choose("run.txt", "text/plain", [0xCF, 0xFA, 0xED, 0xFE, 7, 0]) == .refused(.program))
    }

    @Test func wordsKeepAPlainExtensionAndTheRestAreShareOnly() {
        #expect(decide("Retry.swift", "text/x-swift", Self.words) == .init(viewer: .text, fileExtension: "swift"))
        #expect(decide("model.csv", "text/csv", Self.words) == .init(viewer: .text, fileExtension: "csv"))
        #expect(decide("plan.md", "text/markdown", Self.words) == .init(viewer: .text, fileExtension: "md"))
        #expect(decide("x.json", "application/json", Array("{\"é\": 1}".utf8)) == .init(viewer: .text, fileExtension: "json"))
        #expect(decide("x.weird", "application/octet-stream", Self.words) == .init(viewer: .text, fileExtension: "txt"), "an extension off the list")
        #expect(decide("x.xml", "application/xml", Self.words) == .init(viewer: .text, fileExtension: "txt"), "XML is not kept: a browser reads it")
        #expect(choose("raw.bin", "application/octet-stream", Self.binary) == .shareOnly)
        #expect(choose("raw.txt", "text/plain", [0xC3, 0x28, 0x41]) == .shareOnly, "not UTF-8")
        #expect(choose("cut.txt", "text/plain", Array("caf".utf8) + [0xC3]) == .text, "a character cut by the sniff's end")
    }

    /// The invariant over every sniffed signature, published name and type: Quick Look is only ever handed a file whose name's
    /// extension is on its list and is the sniffed type's own; no viewer names a file with a markup or refused extension but a page.
    @Test func quickLookIsOnlyEverHandedItsOwnTypeUnderItsOwnName() {
        let heads: [(ArtifactViewer.Sniffed, [UInt8])] = [
            (.pdf, Self.pdf), (.png, Self.png), (.jpeg, Self.jpeg), (.gif, Self.gif), (.webp, Self.webp), (.office, Self.office), (.markup, Self.html),
            (.markup, Self.svg), (.archive, Self.zip), (.program, [0x4D, 0x5A, 0, 0]), (.appData, Array("bplist00".utf8)), (.text, Self.words),
            (.unknown, Self.binary),
        ]
        let names = ["a.pdf", "a.png", "a.jpg", "a.jpeg", "a.gif", "a.webp", "a.docx", "a.xlsx", "a.pptx", "a.html", "a.svg", "a.txt", "a.swift", "a.zip",
                     "a.mobileconfig", "a.heic", "a", "a.PDF", "a.pdf.html", "a.html.pdf", "a.xml", "a.bin"]
        let mimes = ["application/pdf", "image/png", "text/html", "image/svg+xml", "text/plain", "application/octet-stream", "application/zip", ""]
        let allowed = Set(ArtifactViewer.quickLookExtensions.values.joined())
        for (sniffed, head) in heads {
            for name in names {
                for mime in mimes {
                    let decision = ArtifactViewer.decide(filename: name, mime: mime, head: head, size: 100)
                    if decision.viewer == .quickLook {
                        let ext = decision.fileExtension ?? ""
                        #expect(allowed.contains(ext) && ArtifactViewer.quickLookExtensions[sniffed]?.contains(ext) == true, "\(sniffed) \(name) \(mime) → \(ext)")
                    }
                    if let ext = decision.fileExtension, ArtifactViewer.markupExtensions.contains(ext) {
                        #expect([.page, .shareOnly].contains(decision.viewer), "\(name) named \(ext) is only ever a page")
                    }
                    if case .refused = decision.viewer { #expect(decision.fileExtension == nil) }
                }
            }
        }
    }

    @Test func aLongLineIsSplitIntoRowsBoundedInBytes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 0x61, count: 1_000_000).write(to: file)
        let text = ArtifactText.rows(of: file)
        #expect(text.cut && text.rows.count == ArtifactText.shown / ArtifactText.row)
        #expect(text.rows.allSatisfy { $0.utf8.count <= ArtifactText.row })
        #expect(ArtifactText.rows(of: Data("a\r\nb\n".utf8), cut: false).rows == ["a", "b", ""])
    }

    @Test func oneCharacterOfAQuarterMegabyteIsCutAndMarked() {
        let cluster = "e" + String(repeating: "\u{0301}", count: 128 * 1024)
        let rows = ArtifactText.rows(of: Data(cluster.utf8), cut: false).rows
        #expect(rows.count == 1 && rows[0].utf8.count <= ArtifactText.character && rows[0].hasSuffix("…"))
        let zalgo = String(repeating: "Z\u{0336}\u{0353}\u{0337}\u{034A}\u{0361}a\u{0334}\u{0359}", count: 5_000)
        #expect(ArtifactText.rows(of: Data(zalgo.utf8), cut: false).rows.allSatisfy { $0.utf8.count <= ArtifactText.row })
    }

    @Test func wordsThatReorderHideOrControlAreTakenOutBeforeTheyAreDrawn() {
        #expect(ArtifactWords.clean("Invoice\u{202E}fdp.exe") == "Invoicefdp.exe")
        #expect(ArtifactWords.clean("a\u{2066}b\u{2069}c\u{0007}d\u{0085}e\ttab") == "abcd e tab")
        #expect(ArtifactWords.clean("one\u{2028}two\u{2029}three\n\n  four") == "one two three four")
        #expect(ArtifactWords.clean("p\u{200B}a\u{200D}y\u{2060}\u{FEFF}\u{00AD}\u{180E}\u{E0041}pal") == "paypal")
        #expect(ArtifactWords.clean("\u{3164}\u{115F}\u{2800} \u{200B}") == "Untitled", "blank-looking fillers alone are nothing visible")
        #expect(Shown(" \u{202E}Q1\u{0000} board  pack\n").text == "Q1 board pack")
    }

    @Test func joinersStayOnlyWhereWritingNeedsThemSoNoneCanHideInAWord() {
        #expect(Shown.clean("p\u{200D}a\u{200C}y\u{200D}pal") == "paypal", "between Latin letters a joiner or non-joiner goes")
        #expect(Shown.clean("\u{200D}\u{1F469}\u{200D}") == "\u{1F469}", "a joiner with a pictograph on one side alone goes")
        #expect(Shown.clean("1\u{200D}\u{1F4BB}") == "1\u{1F4BB}", "a digit is an emoji, not a pictograph")
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", coder = "\u{1F469}\u{1F3FD}\u{200D}\u{1F4BB}", heart = "\u{2764}\u{FE0F}\u{200D}\u{1F525}"
        #expect(Shown.clean(family) == family && Shown.clean(coder) == coder && Shown.clean(heart) == heart)
        let persian = "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}", hindi = "\u{0915}\u{094D}\u{200C}\u{0937}"
        #expect(Shown.clean(persian) == persian && Shown.clean(hindi) == hindi)
        #expect(Shown.clean("a\u{200C}\u{0645}") == "a\u{0645}", "a non-joiner beside a Latin letter goes")
        let scotland = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
        #expect(Shown.clean(scotland + " flag") == scotland + " flag")
        #expect(Shown.clean("\u{1F3F4}\u{E0067}\u{E0062}x") == "\u{1F3F4}x", "tags with no cancel tag are no sequence")
        #expect(Shown.clean("pay\u{E0041}pal\u{E007F}") == "paypal")
        #expect(Shown.clean("Invoice\u{202E}fdp.exe \u{200D}") == "Invoicefdp.exe")
    }

    @MainActor
    @Test func aHoldIsGivenBackOnceForEachTakeWhateverTheOrder() {
        var said: [String] = []
        let hold = PairedHold<String>(take: { said.append("take \($0)") }, give: { said.append("give \($0)") })
        hold.want("a")
        #expect(said.isEmpty, "nothing is taken before the screen shows")
        hold.appear()
        hold.disappear()
        hold.appear()
        hold.want("b")
        hold.want(nil)
        hold.want("c")
        hold.disappear()
        hold.disappear()
        #expect(said == ["take a", "give a", "take a", "give a", "take b", "give b", "take c", "give c"])
        #expect(hold.held == nil)
    }
}
