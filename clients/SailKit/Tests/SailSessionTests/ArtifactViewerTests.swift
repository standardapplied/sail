import Foundation
import SailAPI
@testable import SailSession
import Testing

/// How an artifact's bytes may be shown, decided from what they are (``ArtifactViewer``): a publisher's `kind`, `mime_type` and file
/// name are its own words, so each test lies in one of them.
@Suite struct ArtifactViewerTests {
    private static let pdf = Array("%PDF-1.7\n".utf8)
    private static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
    private static let html = Array("<!DOCTYPE html><html><body><img src=https://tracker.example/x.png></body></html>".utf8)
    private static let svg = Array("<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\"><script>x()</script></svg>".utf8)
    private static let office: [UInt8] = [0x50, 0x4B, 0x03, 0x04] + [UInt8](repeating: 0, count: 22) + [19, 0, 0, 0] + Array("[Content_Types].xml".utf8)
    private static let zip: [UInt8] = [0x50, 0x4B, 0x03, 0x04] + [UInt8](repeating: 0, count: 22) + [5, 0, 0, 0] + Array("a.txt".utf8)

    private func choose(_ filename: String, _ mime: String, _ head: [UInt8], size: Int = 1_000) -> ArtifactViewer {
        ArtifactViewer.choose(filename: filename, mime: mime, head: head, size: size)
    }

    @Test func aPageOrPictureOfMarkupIsAPageWhateverItIsCalled() {
        #expect(choose("report.pdf", "application/pdf", Self.html) == .page, "HTML published as a PDF")
        #expect(choose("chart.png", "image/png", Self.html) == .page)
        #expect(choose("logo.svg", "image/svg+xml", Self.svg) == .page, "an SVG the server infers as an image")
        #expect(choose("notes.txt", "text/plain", Self.svg) == .page, "markup under a text name")
        #expect(choose("page.xhtml", "application/octet-stream", Array("plain words".utf8)) == .page, "an XHTML name is markup whatever it holds")
        #expect(choose("plain.pdf", "text/html", Array("words".utf8)) == .page, "an HTML type is markup whatever it holds")
        #expect(choose("big.html", "text/html", Self.html, size: ArtifactViewer.pageLimit + 1) == .shareOnly)
    }

    @Test func quickLookTakesOnlyAnAllowedSignatureUnderItsOwnName() {
        #expect(choose("pack.pdf", "application/pdf", Self.pdf) == .quickLook)
        #expect(choose("chart.png", "application/octet-stream", Self.png) == .quickLook)
        #expect(choose("deck.pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation", Self.office) == .quickLook)
        #expect(choose("pack.html.pdf", "application/pdf", Self.pdf) == .quickLook)
        #expect(choose("chart.pdf", "application/pdf", Self.png) == .shareOnly, "a signature under another type's name")
        #expect(choose("pack.key", "application/pdf", Self.pdf) == .shareOnly)
        #expect(choose("old.doc", "application/msword", [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) == .shareOnly, "legacy Office cannot be told apart")
        #expect(choose("deck.pptx", "application/zip", Self.zip) == .shareOnly, "a ZIP that is not Office")
    }

    @Test(arguments: ["profile.mobileconfig", "app.ipa", "flow.shortcut", "ticket.pkpass", "scene.usdz", "scene.reality", "page.webarchive", "bundle.zip",
                      "tool.exe", "lib.dylib", "invite.ics", "card.vcf", "disk.dmg"])
    func aRiskyTypeIsNeverPreviewed(filename: String) {
        #expect(choose(filename, "application/octet-stream", Array("plain words".utf8)) == .shareOnly)
        #expect(choose(filename, "application/pdf", Self.pdf) == .shareOnly, "\(filename) refused even with PDF bytes")
    }

    @Test func riskyTypesAndSignaturesAreRefusedWhateverTheyAreCalled() {
        #expect(choose("readme.txt", "application/x-apple-aspen-config", Array("words".utf8)) == .shareOnly)
        #expect(choose("readme.txt", "text/plain", Self.zip) == .shareOnly)
        #expect(choose("readme.txt", "text/plain", Array("bplist00".utf8)) == .shareOnly, "a binary property list (a web archive, a shortcut)")
        #expect(choose("run.txt", "text/plain", [0x7F, 0x45, 0x4C, 0x46, 2, 1]) == .shareOnly)
        #expect(choose("run.txt", "text/plain", [0xCF, 0xFA, 0xED, 0xFE, 7, 0]) == .shareOnly)
    }

    @Test func wordsAreTextAndTheRestShareOnly() {
        #expect(choose("Retry.swift", "text/x-swift", Array("func a() {}\n".utf8)) == .text)
        #expect(choose("model.csv", "text/csv", Array("a,b\n1,2\n".utf8)) == .text)
        #expect(choose("x.json", "application/json", Array("{\"é\": 1}".utf8)) == .text)
        #expect(choose("raw.bin", "application/octet-stream", [0x00, 0x01, 0x02]) == .shareOnly)
        #expect(choose("raw.txt", "text/plain", [0xC3, 0x28, 0x41]) == .shareOnly, "not UTF-8")
        #expect(choose("cut.txt", "text/plain", Array("caf".utf8) + [0xC3]) == .text, "a character cut by the sniff's end")
    }

    @Test func theFileQuickLookIsHandedIsNamedFromItsBytes() {
        #expect(ArtifactViewer.fileExtension(filename: "report.html", head: Self.pdf) == "pdf")
        #expect(ArtifactViewer.fileExtension(filename: "report.pdf", head: Self.html) == "html")
        #expect(ArtifactViewer.fileExtension(filename: "logo.png", head: Self.svg) == "svg")
        #expect(ArtifactViewer.fileExtension(filename: "deck.pptx", head: Self.office) == "pptx")
        #expect(ArtifactViewer.fileExtension(filename: "deck.zip", head: Self.office) == nil)
        #expect(ArtifactViewer.fileExtension(filename: "x.mobileconfig", head: Self.zip) == nil)
    }

    @Test func aLongLineIsSplitIntoBoundedRowsAndTheFileCutAtItsCap() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 0x61, count: 1_000_000).write(to: file)
        let text = ArtifactText.rows(of: file)
        #expect(text.cut && text.rows.count == ArtifactText.shown / ArtifactText.row + 1)
        #expect(text.rows.allSatisfy { $0.count <= ArtifactText.row })
        #expect(ArtifactText.rows(of: Data("a\r\nb\n".utf8), cut: false).rows == ["a", "b", ""])
    }

    @Test func wordsThatReorderOrControlAreTakenOutBeforeTheyAreDrawn() {
        #expect(ArtifactWords.clean("Invoice\u{202E}fdp.exe") == "Invoicefdp.exe")
        #expect(ArtifactWords.clean("a\u{2066}b\u{2069}c\u{0007}d\u{0085}e\ttab") == "abcde tab")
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
