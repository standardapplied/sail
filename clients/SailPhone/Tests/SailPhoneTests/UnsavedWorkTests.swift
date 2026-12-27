import Foundation
import SailAPI
@testable import SailPhoneShell
import SailPhoneShellDemo
import Testing

/// A page holding words not saved (the knowledge editor) is asked before any change of place takes it off its path: a place chosen, a
/// path replaced, a pop; the change waits for the person's answer and is made once they let the words go. A clean page, or a change
/// that keeps the page, asks nothing.
@MainActor
struct UnsavedWorkTests {
    private final class Editor: UnsavedWork {
        let page: PhoneDestination
        var holdsUnsaved = true
        var asked: [@MainActor () -> Void] = []

        init(_ page: PhoneDestination) {
            self.page = page
        }

        func askToLeave(_ leave: @escaping @MainActor () -> Void) {
            asked.append(leave)
        }
    }

    private let editing = PhoneDestination.knowledge(.edit(.company, file: "knw_1", path: "pricing.md"))

    private func shell() -> (PhoneShellModel, Editor) {
        let shell = PhoneShellModel(phase: .signedIn(FakeShell.me))
        shell.select(.knowledge(.top(.company)))
        shell.push(editing)
        let editor = Editor(editing)
        shell.guardUnsaved(editor)
        return (shell, editor)
    }

    @Test func aPlaceChosenWaitsForThePersonToLetTheirWordsGo() throws {
        let (shell, editor) = shell()
        shell.select(.agents)
        #expect(shell.path(of: .home).last == editing && editor.asked.count == 1, "asked, not gone")
        let leave = try #require(editor.asked.first)
        leave()
        #expect(shell.path(of: .home) == [.agents])
        shell.select(.home)
        #expect(editor.asked.count == 1, "let go, it asks no more")
    }

    @Test func aPopAndAReplacedPathAskTooAndACleanPageOrAKeptPageAsksNothing() {
        let (shell, editor) = shell()
        shell.pop(editing)
        shell.setPath([], of: .home)
        #expect(editor.asked.count == 2 && shell.path(of: .home).last == editing)
        shell.push(.knowledge(.diff(file: "knw_1", path: "pricing.md", from: 1, to: 2)))
        #expect(editor.asked.count == 2 && shell.path(of: .home).count == 3, "a page pushed over it keeps it")
        shell.selectTab(.inbox)
        #expect(editor.asked.count == 2, "another tab keeps it on its own path")
        editor.holdsUnsaved = false
        shell.selectTab(.home)
        shell.setPath([], of: .home)
        #expect(editor.asked.count == 2 && shell.path(of: .home).isEmpty)
    }
}
