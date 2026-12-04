import SailAPI
import SailKitTestSupport
import SailPhoneShell
import SailSurface
import SailTouch
import SailWorkbench
import Testing
import UIKit

/// New Session's sheet on the phone: what it says of each answer the kit's model reads, what its
/// rows and its primary do, and that it tells whoever is under it when it has gone, as every sheet
/// a terminal's screen presents must.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NewSessionSheetTests {
    private static func agents(_ name: String) throws -> WorkspaceAgents {
        try Endpoint.agents(workspace: "any", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: try Exchange(name).body))
    }

    private static func sheet(_ name: String, workspace: String = "dock") throws -> NewSessionSheet {
        let sheet = NewSessionSheet(NewSession.Content(.agents(try agents(name)), memory: ModeMemory()), workspace: workspace, type: try TouchType(directory: TouchTests.fonts))
        sheet.loadViewIfNeeded()
        return sheet
    }

    private static func rows(_ sheet: NewSessionSheet) -> [TouchRow] {
        sheet.list.groups.flatMap(\.rows)
    }

    @Test func everySheetATerminalsScreenPresentsSaysWhenItHasGone() throws {
        let type = try TouchType(directory: TouchTests.fonts)
        let sheets: [UIViewController] = [
            try Self.sheet("workspace-agents-dock"), PickerSheet(title: "dock", type: type),
            AskSheet("Paste 2 lines?", detail: PasteQuestion.detail, action: PasteQuestion.action, type: type) { _ in },
        ]
        var gone = 0
        for sheet in sheets {
            let parting = try #require(sheet as? any PartingSheet)
            parting.onGone = { gone += 1 }
            sheet.loadViewIfNeeded()
            sheet.viewDidDisappear(false)
        }
        #expect(gone == sheets.count)
    }

    @Test func itListsEachHarnessThenTheShellAndStartsTheChosenOne() throws {
        let sheet = try Self.sheet("workspace-agents-dock")
        guard case let .offered(panel) = sheet.content, case let .harness(harness) = panel.chosen, let offer = panel.offer(harness) else {
            Issue.record("dock offers no harness")
            return
        }
        let kinds = sheet.list.groups.first?.rows ?? []
        #expect(kinds.map(\.content.name) == panel.choices.map { panel.name(of: $0) })
        #expect(kinds.map(\.content.checked) == panel.choices.map { $0 == panel.chosen })
        #expect(sheet.list.groups.last?.head == offer.display)
        #expect(sheet.list.groups.last?.rows.map(\.content.name).suffix(2) == [NewSessionWords.mode, NewSessionWords.signIn])
        #expect(sheet.text.first == "New session in dock")
        #expect(sheet.text.last == NewSessionWords.primary(panel.readiness))
        var started: [AgentStart?] = []
        sheet.onStart = { start, _ in started.append(start) }
        sheet.primary.sendActions(for: .touchUpInside)
        #expect(started.map { $0?.harness } == [harness])
    }

    @Test func theShellChosenOpensAShellAndShowsNoHarnesssOptions() throws {
        let sheet = try Self.sheet("workspace-agents-dock")
        var started: [AgentStart?] = []
        sheet.onStart = { start, _ in started.append(start) }
        try #require(sheet.list.groups.first?.rows.last).sendActions(for: .touchUpInside)
        #expect(sheet.list.groups.count == 1)
        #expect(sheet.primary.title == NewSessionWords.openShell)
        sheet.primary.sendActions(for: .touchUpInside)
        #expect(started == [nil])
    }

    @Test func aRowWithOneChoiceSaysItAndOpensNothing() throws {
        let sheet = try Self.sheet("workspace-agents-dock")
        #expect(try #require(Self.rows(sheet).first { $0.content.name == NewSessionWords.mode }).content.opens)
        try #require(sheet.list.groups.first?.rows.dropFirst().first).sendActions(for: .touchUpInside)
        let mode = try #require(Self.rows(sheet).first { $0.content.name == NewSessionWords.mode })
        #expect(!mode.content.opens && mode.content.end?.isEmpty == false)
        mode.sendActions(for: .touchUpInside)
        #expect(sheet.picker == nil)
    }

    @Test func anotherPersonsWorkspaceSaysWhyAndStillOpensAShell() throws {
        let sheet = try Self.sheet("workspace-agents-not-yours")
        let refusal = try #require(try Self.agents("workspace-agents-not-yours").refusal)
        #expect(sheet.text == ["New session in dock", refusal.message, "Open a shell in it, or start the agent in a workspace of your own.", NewSessionWords.openShell])
        var shells = 0
        sheet.onShell = { shells += 1 }
        sheet.primary.sendActions(for: .touchUpInside)
        #expect(shells == 1)
    }

    @Test func aRefusalThatOpensNoShellOffersNoPrimary() throws {
        let sheet = try Self.sheet("workspace-agents-owner-gone")
        let refusal = try #require(try Self.agents("workspace-agents-owner-gone").refusal)
        #expect(sheet.primary.isHidden)
        #expect(sheet.text == ["New session in dock", refusal.message] + [NewSessionWords.remedy(refusal)].compactMap(\.self))
    }

    @Test func aStoppedWorkspaceSaysSoFirst() throws {
        let sheet = try Self.sheet("workspace-agents-stopped-no-login", workspace: "quay")
        #expect(sheet.text.dropFirst().first == NewSessionWords.stopped("quay"))
        #expect(try Self.sheet("workspace-agents-dock").text.contains(NewSessionWords.stopped("dock")) == false)
    }

    @Test func theAnswerThatReadTheSignInsIsShownOverTheQuickOne() throws {
        let quick = try Self.agents("workspace-agents-dock-quick"), full = try Self.agents("workspace-agents-dock-signed-in")
        let sheet = NewSessionSheet(NewSession.Content(.agents(quick), memory: ModeMemory()), workspace: "dock", type: try TouchType(directory: TouchTests.fonts))
        sheet.loadViewIfNeeded()
        let before = sheet.text
        sheet.read(full, over: quick, preference: .terminal)
        guard case let .offered(read) = sheet.content else {
            Issue.record("the full read refused")
            return
        }
        #expect(read.agents == full && sheet.text != before)
        sheet.read(quick, over: quick, preference: .terminal)
        guard case let .offered(kept) = sheet.content else { return }
        #expect(kept.agents == full)
    }
}
