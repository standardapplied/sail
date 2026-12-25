import QuickLook
import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI
import UIKit
import WebKit

/// How a preview shows an artifact's bytes once they are written: the system's Quick Look (PDFs, images, Office files), the app's own
/// text view (code, data, CSV, plain and Markdown words, which Quick Look sets as a bare page or a table too small to read), or a page drawn with no script and
/// nothing fetched (``SafePage``). Too large to read as words, words go to Quick Look; too large to draw, a page is offered to share.
enum ArtifactShow: Equatable {
    case quickLook
    case text
    case page
    case none

    /// The most bytes read as words in the text view, and drawn as a page.
    static let textLimit = 1_000_000, pageLimit = 5_000_000
    /// The most bytes fetched as a preview opens: a larger artifact waits for the person's Download, so a phone on a metered network
    /// does not fetch 50 MB unasked.
    static let fetchLimit = 20_000_000

    init(_ artifact: Artifact) {
        let mime = artifact.mimeType.lowercased()
        let words = mime.hasPrefix("text/csv") || mime.hasPrefix("text/tab-separated-values") || mime.hasPrefix("text/plain") || mime.hasPrefix("text/markdown") || mime.contains("json") || mime.contains("yaml") || mime.contains("xml")
        switch artifact.kind {
        case .known(.html): self = artifact.sizeBytes <= Self.pageLimit ? .page : .none
        case .known(.code): self = artifact.sizeBytes <= Self.textLimit ? .text : .quickLook
        case .known(.data) where words, .known(.doc) where words, .known(.sheet) where words: self = artifact.sizeBytes <= Self.textLimit ? .text : .quickLook
        default: self = .quickLook
        }
    }
}

/// The system's Quick Look over one file, in the page it is pushed in: what it cannot draw it says itself, with the file's name.
struct QuickLookView: UIViewControllerRepresentable {
    let file: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.file != file else { return }
        context.coordinator.file = file
        controller.reloadData()
    }

    func makeCoordinator() -> Shown {
        Shown(file: file)
    }

    final class Shown: NSObject, QLPreviewControllerDataSource {
        var file: URL

        init(file: URL) {
            self.file = file
        }

        func numberOfPreviewItems(in _: QLPreviewController) -> Int {
            1
        }

        func previewController(_: QLPreviewController, previewItemAt _: Int) -> any QLPreviewItem {
            file as NSURL
        }
    }
}

/// An artifact's words, in the code face, a line at a time so a long file draws only what is on screen; selectable. Read off the main
/// thread, at most ``ArtifactShow/textLimit`` bytes, as UTF-8 with what is not mended.
struct TextFileView: View {
    let file: URL
    @State private var lines: [String]?
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array((lines ?? []).enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .sailMono(.code)
                        .foregroundStyle(Color(look.text))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, Look.Space.xl)
            .padding(.vertical, Look.Space.l)
        }
        .task(id: file) { lines = await Self.read(file) }
        .accessibilityIdentifier("artifact-text")
    }

    private static func read(_ file: URL) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: ArtifactShow.textLimit)) ?? Data()
            return String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
        }.value
    }
}

/// An HTML artifact drawn as a page that can do nothing but be read (WIRE.md section 4za serves it as an attachment under
/// `Content-Security-Policy: sandbox`): no script, no store of its own kept (a fresh one that writes nothing to disk), nothing fetched
/// from any address (every load but the file itself and inline data is blocked before it is asked), no navigation away from it,
/// no window opened. The file is in a folder of its own, the only one the page may read, written by the app with its own token; the
/// page never sees the token, nor any cookie or credential of the app's.
struct SafePage: UIViewRepresentable {
    let file: URL

    /// Every load blocked but the file the page is and the data inline in it.
    static let rules = """
    [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]
    """

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsInlineMediaPlayback = false
        let page = WKWebView(frame: .zero, configuration: configuration)
        page.navigationDelegate = context.coordinator
        page.uiDelegate = context.coordinator
        page.allowsLinkPreview = false
        page.isOpaque = false
        page.accessibilityIdentifier = "artifact-page"
        context.coordinator.load(file, in: page)
        return page
    }

    func updateUIView(_: WKWebView, context _: Context) {}

    func makeCoordinator() -> Guard {
        Guard(file: file)
    }

    /// Lets the page load its own file once and nothing after, and opens no window.
    @MainActor
    final class Guard: NSObject, WKNavigationDelegate, WKUIDelegate {
        let file: URL
        private var loaded = false

        init(file: URL) {
            self.file = file
        }

        func load(_ file: URL, in page: WKWebView) {
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "sail.artifact.page", encodedContentRuleList: SafePage.rules) { [weak page] rules, _ in
                guard let page, let rules else { return }
                page.configuration.userContentController.add(rules)
                page.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
            }
        }

        func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let first = !loaded && action.request.url?.standardizedFileURL == file.standardizedFileURL
            if first { loaded = true }
            let inPage = action.navigationType == .other && action.targetFrame?.isMainFrame == false
            decisionHandler(first || inPage ? .allow : .cancel)
        }

        func webView(_: WKWebView, createWebViewWith _: WKWebViewConfiguration, for _: WKNavigationAction, windowFeatures _: WKWindowFeatures) -> WKWebView? {
            nil
        }
    }
}

/// How far an artifact's bytes have come: a thin line in the page's ink over its hairline, the width of the screen, under the bar.
struct ArrivingBar: View {
    let part: Double
    @Environment(\.look) private var look

    var body: some View {
        GeometryReader { room in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color(look.separator))
                Rectangle().fill(Color(look.text)).frame(width: room.size.width * min(max(part, 0), 1))
            }
        }
        .frame(height: ArtifactPreviewMeasure.bar)
        .accessibilityElement()
        .accessibilityLabel("Downloading")
        .accessibilityValue("\(Int((part * 100).rounded())) percent")
    }
}

enum ArtifactPreviewMeasure {
    /// The arriving bar's height: two hairlines, the system's own progress line.
    static let bar = 2 * Look.hairline
    /// The glyph over an artifact's name on its page while its bytes arrive.
    static let glyph = TouchFont.SymbolSize.hero
}
