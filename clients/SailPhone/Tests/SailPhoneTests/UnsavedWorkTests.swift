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

    /// Every form page's guard: the leave waits for the person's answer and goes on once, Keep editing drops it, and a page that may
    /// not be left just now drops it at once.
    @Test func theWatcherKeepsTheLeaveForTheAnswerAndLetsItGoOnOnce() {
        let watcher = EditWatcher()
        var asked = 0, left = 0
        var leavable = true
        watcher.ask = {
            asked += 1
            return leavable
        }
        watcher.askToLeave { left += 1 }
        #expect(asked == 1 && watcher.leave != nil)
        #expect(watcher.goOn() && left == 1 && watcher.leave == nil)
        #expect(!watcher.goOn() && left == 1, "it goes on once")
        watcher.askToLeave { left += 1 }
        watcher.stay()
        #expect(!watcher.goOn() && left == 1, "kept editing: the leave is dropped")
        leavable = false
        watcher.askToLeave { left += 1 }
        #expect(asked == 3 && watcher.leave == nil, "a page that may not be left drops the leave")
    }

    /// The watcher keeps the leave itself, so the closures a page gives it need nothing of it: guarding a page and asking it to leave
    /// keeps neither the watcher nor what the page's closures hold alive once the page lets go of them.
    @Test func theWatcherHoldsNothingAliveOnceThePageGoes() {
        final class Page {}
        var watcher: EditWatcher? = EditWatcher()
        var page: Page? = Page()
        weak var gonePage = page
        weak var goneWatcher = watcher
        watcher?.holds = { [weak page] in page != nil }
        watcher?.ask = { [weak page] in page != nil }
        watcher?.askToLeave {}
        #expect(watcher?.holdsUnsaved == true && watcher?.leave != nil)
        page = nil
        #expect(gonePage == nil && watcher?.holdsUnsaved == false)
        watcher = nil
        #expect(goneWatcher == nil, "the watcher's leave holds nothing of it")
    }
}
