import QuickLook
import SailAPI
import SailDesign
import SailSession
import SailTouchLook
import SwiftUI
import UIKit
import WebKit

/// The system's Quick Look over one file, in the page it is pushed in: only a file whose bytes sniffed as a type on the allow-list,
/// named by the app from that type (``ArtifactViewer``). A link in it opens only where it is `https`.
struct QuickLookView: UIViewControllerRepresentable {
    let file: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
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

    /// Whether Quick Look may open `url`, a link in what it shows: an `https` address alone.
    nonisolated static func opens(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil
    }

    final class Shown: NSObject, @MainActor QLPreviewControllerDataSource, @MainActor QLPreviewControllerDelegate {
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

        func previewController(_: QLPreviewController, shouldOpen url: URL, for _: any QLPreviewItem) -> Bool {
            QuickLookView.opens(url)
        }

        func previewController(_: QLPreviewController, editingModeFor _: any QLPreviewItem) -> QLPreviewItemEditingMode {
            .disabled
        }
    }
}

/// An artifact's words, in the code face, a row at a time so a long file draws only what is on screen; selectable. Read and split off
/// the main actor (``ArtifactText``): at most its first 256 KB, said under the rows when the file holds more, which Share gives whole.
public struct TextFileView: View {
    let file: URL
    @State private var text: ArtifactText.Rows?
    @Environment(\.look) private var look

    /// The words of `file`, a file of the app's own.
    public init(file: URL) {
        self.file = file
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array((text?.rows ?? []).enumerated()), id: \.offset) { _, row in
                    Text(row.isEmpty ? " " : row)
                        .sailMono(.code)
                        .foregroundStyle(Color(look.text))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if text?.cut == true {
                    Text(ArtifactWords.cut(ArtifactText.shown))
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .padding(.top, Look.Space.l)
                        .accessibilityIdentifier("artifact-text-cut")
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, Look.Space.xl)
            .padding(.vertical, Look.Space.l)
        }
        .task(id: file) {
            let file = file
            text = await Task.detached(priority: .userInitiated) { ArtifactText.rows(of: file) }.value
        }
        .accessibilityIdentifier("artifact-text")
    }
}

/// An HTML or SVG artifact drawn as a page that can do nothing but be read (WIRE.md section 4za serves it as an attachment under
/// `Content-Security-Policy: sandbox`): no script, a store of its own that writes nothing to disk, nothing fetched from any address
/// (every load but the file itself and inline data is blocked before it is asked, ``rules``), no navigation but the file's own load
/// (``allows(_:mainFrame:file:loaded:)``), no window opened, and no menu on a long press of a link. The file is in a folder of its
/// own, the only one the page may read, written by the app with its own token; the page never sees the token, nor any cookie or
/// credential of the app's.
struct SafePage: UIViewRepresentable {
    let file: URL

    /// Every load blocked but the file the page is and the data inline in it.
    static let rules = """
    [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]
    """

    /// Whether the page may go to `url`: the main frame to the file, once; a frame inside it to the file, `about:blank` or inline
    /// data; nothing else, a link pressed included.
    static func allows(_ url: URL?, mainFrame: Bool, file: URL, loaded: Bool) -> Bool {
        guard let url else { return false }
        let isFile = url.isFileURL && url.standardizedFileURL == file.standardizedFileURL
        if mainFrame { return isFile && !loaded }
        return isFile || url.absoluteString == "about:blank" || url.scheme?.lowercased() == "data"
    }

    func makeUIView(context: Context) -> WKWebView {
        Self.page(guarded: context.coordinator)
    }

    /// The page view, its file loaded once its rules are in place, guarded by `guarding` (its navigation, windows and menus).
    static func page(guarded guarding: Guard) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsInlineMediaPlayback = false
        let page = WKWebView(frame: .zero, configuration: configuration)
        page.navigationDelegate = guarding
        page.uiDelegate = guarding
        page.allowsLinkPreview = false
        page.isOpaque = false
        page.accessibilityIdentifier = "artifact-page"
        guarding.load(in: page)
        return page
    }

    func updateUIView(_: WKWebView, context _: Context) {}

    func makeCoordinator() -> Guard {
        Guard(file: file)
    }

    /// Lets the page load its own file once and nothing after, opens no window and shows no menu.
    @MainActor
    final class Guard: NSObject, WKNavigationDelegate, WKUIDelegate {
        let file: URL
        private var loaded = false

        init(file: URL) {
            self.file = file
        }

        func load(in page: WKWebView) {
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "sail.artifact.page", encodedContentRuleList: SafePage.rules) { [weak page, file] rules, _ in
                guard let page, let rules else { return }
                page.configuration.userContentController.add(rules)
                page.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
            }
        }

        func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let main = action.targetFrame?.isMainFrame ?? true
            let allowed = SafePage.allows(action.request.url, mainFrame: main, file: file, loaded: loaded)
            if allowed, main { loaded = true }
            decisionHandler(allowed ? .allow : .cancel)
        }

        func webView(_: WKWebView, createWebViewWith _: WKWebViewConfiguration, for _: WKNavigationAction, windowFeatures _: WKWindowFeatures) -> WKWebView? {
            nil
        }

        func webView(_: WKWebView, contextMenuConfigurationFor _: WKContextMenuElementInfo, completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void) {
            completionHandler(nil)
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
    /// The share confirmation's height before it is measured: its title, a sentence of two lines and its buttons, with a sheet's
    /// padding.
    static let confirmation = 220.0
}
