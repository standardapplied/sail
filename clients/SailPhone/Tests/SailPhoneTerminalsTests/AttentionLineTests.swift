import Foundation
import SailDesign
import SailPanels
import Testing
@testable import SailPhoneTerminals

/// What a terminal's row says it asks of the person: "Needs you" in words, then the program's own words where they say more.
struct AttentionLineTests {
    private let at = Date(timeIntervalSince1970: 0)

    @Test func needsYouLeadsAndTheProgramsWordsFollow() {
        let titled = CloudTerminalsModel.Wants(reason: .notification(title: "Codex", body: ""), at: at)
        #expect(AttentionLine.after(titled) == "Codex" && AttentionLine.said(titled) == "Needs you, Codex")
        let plain = CloudTerminalsModel.Wants(reason: .blocked(nil, ""), at: at)
        #expect(AttentionLine.after(plain) == nil && AttentionLine.said(plain) == "Needs you", "nothing said twice")
        let body = CloudTerminalsModel.Wants(reason: .notification(title: "", body: "Tests are green"), at: at)
        #expect(AttentionLine.said(body) == "Needs you, Tests are green")
        let done = CloudTerminalsModel.Wants(reason: .done(""), at: at)
        #expect(AttentionLine.said(done) == "Finished", "a finished program needs no one")
    }
}
