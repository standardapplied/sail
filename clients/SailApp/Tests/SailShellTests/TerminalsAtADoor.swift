import AppKit
import Foundation
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import Testing

/// The Terminals place over a ``FakeRunnerDoor`` playing this Mac's host, in a window never ordered in: its host listed, then
/// terminals opened by New terminal, each attached through the door.
@MainActor
enum TerminalsAtADoor {
    /// This Mac's host as the door plays it, never started by the app.
    static func host(at door: FakeRunnerDoor) -> LocalHost {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-mac-door-\(UUID().uuidString.prefix(8))")
        return LocalHost(binary: nil, address: .tcp(host: "127.0.0.1", port: door.port), log: folder.appending(path: "host.log").path, copies: folder)
    }

    /// The place in `look` over `door`, its host listed and `count` terminals opened, each attached with nothing said over it.
    static func opened(_ count: Int, at door: FakeRunnerDoor, look: Look = .light) async throws -> (terminals: TerminalsView, window: NSWindow) {
        let terminals = try ChannelsViewTests.terminals(look, host: Self.host(at: door))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = terminals
        terminals.restore()
        try #require(await Support.until(10) { terminals.listing == .listed }, "the host was never listed: \(terminals.listing)")
        for _ in 0 ..< count {
            terminals.newTerminal()
        }
        let attached = await Support.until(10) {
            terminals.panes.count == count && terminals.panes.values.allSatisfy { $0.attachedOnce && $0.status.says == nil }
        }
        try #require(attached, "the terminals did not attach: \(terminals.panes.values.map { $0.status.says ?? "nothing said" })")
        return (terminals, window)
    }

    /// Terminal `session` closed as its row's Close closes it, its question, where one is asked, answered Close.
    static func close(_ session: String, in terminals: TerminalsView, window: NSWindow) {
        terminals.close(session)
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
    }
}
