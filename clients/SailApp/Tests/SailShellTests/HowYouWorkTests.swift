import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// Account ▸ How you work (4l): Chat, Terminal or Both, read from and put to `/v1/me/preferences`,
/// in the Account pane's own row.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct HowYouWorkTests {
    @Test func howYouWorkSaysTheChoiceAndPutsANewOne() async throws {
        let server = RecordedServer([try Exchange("whoami"), try Exchange("preferences"), try Exchange("preferences-set")])
        let (pane, window) = try await AccountPaneTests.signedIn(server)
        defer { window.orderOut(nil) }
        #expect(pane.eyebrows.map(\.stringValue).contains("How you work"))
        #expect(pane.workRow.title.stringValue == "Chat" && pane.workRow.detail.stringValue == AccountPage.works(.chat))
        let menu = try #require(pane.workChoice.menu)
        #expect(menu.items.map(\.title) == ["Chat", "Terminal", "Both"] && menu.items.first?.state == .on)
        let both = try #require(menu.items.firstIndex { $0.title == "Both" })
        menu.performActionForItem(at: both)
        await pane.acting?.value
        #expect(pane.workRow.title.stringValue == "Both")
        let put = await server.requests.last { $0.method == .put }
        #expect(put?.path == "/v1/me/preferences")
        let body = try #require(put?.body)
        #expect(String(decoding: body, as: UTF8.self).contains(#""session_form":"both""#))
    }
}
