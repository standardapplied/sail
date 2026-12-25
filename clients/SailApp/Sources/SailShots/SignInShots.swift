import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
import SailPanels
import SailShell
import SwiftUI

/// The Mac's sign-in sheet (``GuidedSheetView``) in each state the model puts it in, drawn from the one model the app holds
/// (``GuidedSignIns``) over a server the shots play: its page on its way; a code to paste, before the page was opened and after, a code
/// typed, being sent, refused in the server's words, its sending not confirmed, and a code of it still being checked; a code to enter
/// on the page, before and while it waits on the browser; and over in the server's words. Its pages and codes are obviously fake.
extension Shots {
    /// What the shots' server answers a sign-in with: the server's own words, the pages and codes made up.
    struct SignInDesk: Transport {
        enum Code: Sendable {
            case done, malformed, refused, unanswered, hangs
        }

        let starts: Bool
        let code: Code
        /// What a read of the flow answers; none, it is never answered.
        let read: Data?

        init(starts: Bool = true, code: Code = .done, read: [String: Any]? = nil) {
            self.starts = starts
            self.code = code
            self.read = read.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        }

        static var paste: [String: Any] {
            [
                "schema_version": 1, "id": "sflow_shots", "harness": "claude-code", "state": "awaiting_code", "url": "https://example.com/sign-in",
                "code_required": true, "code_hint": "Paste the code from Claude, including the # in the middle.", "expires_at": "2099-01-01T00:00:00.000Z",
            ]
        }

        static var device: [String: Any] {
            [
                "schema_version": 1, "id": "sflow_shots", "harness": "codex", "state": "awaiting_browser", "url": "https://example.com/device",
                "user_code": "ABCD-EFGH", "code_required": false, "hint": "First turn it on in ChatGPT's security settings.", "expires_at": "2099-01-01T00:00:00.000Z",
            ]
        }

        func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
            let harness = request.path.split(separator: "/").dropFirst(2).first.map(String.init) ?? ""
            switch (request.method, request.path.hasSuffix("/code")) {
            case (.post, false):
                if !starts { await Self.never() }
                return Self.answer(201, harness == "codex" ? Self.device : Self.paste)
            case (.post, true):
                switch code {
                case .done: return Self.answer(200, ["schema_version": 1, "id": "sflow_shots", "harness": harness, "state": "completed", "code_required": true])
                case .malformed: return Self.refusal(422, "invalid_request", "That doesn't look like the full code. Copy all of it, including the # in the middle.")
                case .refused: return Self.refusal(409, "conflict", Shots.refusedWords)
                case .unanswered: return Self.refusal(503, "terminal_unavailable", "Timed out waiting for Claude Code to verify the code. Try again.")
                case .hangs: await Self.never()
                }
            case (.get, _):
                guard let read else { await Self.never() }
                return HTTPResponse(status: 200, headers: ["seq": "1"], body: read)
            default:
                return HTTPResponse(status: 204, headers: ["seq": "1"], body: Data())
            }
        }

        func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
            throw .unexpected(route: request.route, status: 404)
        }

        /// An answer that never comes, as a request on its way stands.
        private static func never() async -> Never {
            await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
            fatalError("never answered")
        }

        private static func answer(_ status: Int, _ body: [String: Any]) -> HTTPResponse {
            HTTPResponse(status: status, headers: ["seq": "1"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        }

        private static func refusal(_ status: Int, _ code: String, _ message: String) -> HTTPResponse {
            answer(status, ["schema_version": 1, "error": ["code": code, "message": message, "field_errors": [] as [Any]]])
        }
    }

    /// One state of the sheet: its name, the server it is played over, the harness, and what the person did on it.
    struct SignInState {
        let name: String
        var desk = SignInDesk()
        var harness = "claude-code"
        var opened = false
        var typed: String?
        var submits = false
    }

    static let fakeCode = "fake-code-0000#fake-state-0000"
    /// The server's words for a code the harness refused (`wire/refusal-agent-sign-in-code-refused`).
    nonisolated static let refusedWords = "Couldn't log in: That code wasn't accepted. It may be incomplete, expired, already used, or from an earlier sign-in attempt. Sign in again to get a new code."

    static let signInStates = [
        SignInState(name: "starting", desk: SignInDesk(starts: false)),
        SignInState(name: "paste"),
        SignInState(name: "paste-opened-typed", opened: true, typed: fakeCode),
        SignInState(name: "paste-submitting", desk: SignInDesk(code: .hangs), opened: true, typed: fakeCode, submits: true),
        SignInState(name: "paste-malformed", desk: SignInDesk(code: .malformed), opened: true, typed: "fake-code-0000", submits: true),
        SignInState(name: "paste-unconfirmed", desk: SignInDesk(code: .unanswered), opened: true, typed: fakeCode, submits: true),
        SignInState(name: "paste-checking", desk: SignInDesk(code: .refused), opened: true, typed: fakeCode, submits: true),
        SignInState(
            name: "ended", desk: SignInDesk(code: .refused, read: ["schema_version": 1, "id": "sflow_shots", "harness": "claude-code", "state": "failed", "code_required": true,
                                                                   "error": refusedWords]),
            opened: true, typed: fakeCode, submits: true
        ),
        SignInState(name: "device", harness: "codex"),
        SignInState(name: "device-waiting", harness: "codex", opened: true),
    ]

    /// The model put in `state`: started, its answer awaited, then what the person did, each answer awaited.
    static func signIns(_ state: SignInState) async -> GuidedSignIns {
        let client = SailClient(transport: state.desk, token: "shots")
        let model = GuidedSignIns(client: { client })
        model.start(state.harness, named: EnvironmentWords.agent(state.harness), thread: nil, host: .app)
        guard state.desk.starts else { return model }
        await settled { model.flow(of: state.harness)?.url != nil }
        if state.opened { model.openedPage(of: state.harness) }
        if let typed = state.typed { model.type(typed, in: state.harness) }
        if state.submits {
            model.submit(state.harness)
            await settled {
                guard case let .pasting(paste)? = model.flow(of: state.harness)?.stage else { return true }
                return paste.said != nil && paste.said != .checking
            }
        }
        return model
    }

    /// Turns of the main actor until `condition` holds, a bounded number.
    private static func settled(_ condition: () -> Bool) async {
        for _ in 0 ..< 1000 where !condition() {
            await Task.yield()
        }
    }

    /// Every state's sheet in both looks, into `sign-in/` in the folder.
    static func signIn(into folder: URL) async throws {
        let sheets = folder.appending(path: "sign-in")
        try FileManager.default.createDirectory(at: sheets, withIntermediateDirectories: true)
        for state in signInStates {
            let model = await signIns(state)
            guard let face = GuidedSheetFace.of(model, state.harness) else { continue }
            let code = model.flow(of: state.harness)?.code ?? ""
            for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
                let sheet = GuidedSheetView(face: face, code: .constant(code), copy: { _ in }, press: { _ in })
                    .environment(\.look, look)
                    .environment(\.mono, mono)
                    .environment(\.serif, serif)
                try hosted(sheet, look: look, to: sheets.appending(path: "\(state.name)-\(lookName).png"))
            }
        }
    }

    /// `view` drawn at 2x in a window of its own that is never ordered in, as AppKit draws it: unlike `ImageRenderer`, it draws the
    /// views AppKit backs, the code's field among them.
    static func hosted(_ view: some View, look: Look, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let scale = 2.0
        guard let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(Double(host.bounds.width) * scale), pixelsHigh: Int(Double(host.bounds.height) * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw CocoaError(.fileWriteUnknown) }
        image.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: image)
        guard let png = image.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        print(url.path)
    }
}
