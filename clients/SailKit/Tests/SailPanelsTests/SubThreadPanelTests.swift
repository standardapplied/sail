import Foundation
import SailAPI
import SailDesign
import SailSession
@testable import SailPanels
import Testing

/// Home's side panel's model alone: a thread that has sub-threads lists them under it once the person shows them, theirs under
/// them, as far as they are held; which threads show theirs is kept; what the arrow keys and the notes do; and which folded threads
/// carry the needs-you dot.
@MainActor
@Suite struct SubThreadPanelTests {
    typealias Panel = ChannelsPanelModelTests
    static let app = Panel.app

    static func thread(_ id: String, children: Int = 0, needsYou: Bool = false) -> ThreadRowFacts {
        let status = needsYou ? Status(.needsYou, said: "Needs you") : nil
        return ThreadRowFacts(key: .thread(id), row: TwoLineRow(title: "Thread \(id)", time: "", detail: "", status: status, keepsGlyphSlot: true), children: children)
    }

    static func threads(_ rows: [ThreadRowFacts]) -> [String: ChannelThreads] {
        [app: .rows(rows, more: false, failed: nil)]
    }

    /// A model showing the app channel's `rows`, the sub-threads held as `children`, and how many times it asked for a listing.
    static func model(_ rows: [ThreadRowFacts], children: [String: ThreadChildren] = [:], defaults: UserDefaults = Support.defaults()) -> (ChannelsPanelModel, Panel.Told) {
        let (model, told) = Panel.model(defaults)
        model.show(Panel.entries, chosen: app, open: nil, threads: threads(rows), children: children)
        return (model, told)
    }

    @Test func aThreadsSubThreadsShowUnderItOnlyOnceThePersonShowsThem() throws {
        let rows = [Self.thread("p", children: 2), Self.thread("q")]
        let (model, _) = Self.model(rows, children: ["p": ThreadChildren(rows: [Self.thread("c1"), Self.thread("c2")])])
        var listings = 0
        model.onListing = { listings += 1 }
        #expect(model.lines.map(\.id) == [Self.app, "p", "q", Panel.web] && model.listing.isEmpty && !model.isExpanded("p"))
        model.setExpanded("p", true)
        #expect(model.lines.map(\.id) == [Self.app, "p", "c1", "c2", "q", Panel.web] && model.listing == ["p"] && listings == 1)
        #expect(model.lines.contains(.child(Self.thread("c1"), channel: Self.app, parent: "p", level: 2)))
        #expect(model.walked == [Self.app, "p", "c1", "c2", "q", Panel.web] && model.titles["c2"] == "Thread c2")
        #expect(model.said(under: "p") == ["Thread c1", "Thread c2"] && model.said(of: Self.app) == ["Thread p", "Thread q"])
        model.setExpanded("p", false)
        #expect(model.lines.map(\.id) == [Self.app, "p", "q", Panel.web] && model.listing.isEmpty && listings == 2)
        model.setExpanded("q", true)
        #expect(model.listing.isEmpty && listings == 2, "a thread with no sub-threads lists none")
    }

    @Test func subThreadsNotReadStandAsASkeletonThenSayWhyTheyCouldNotBeRead() throws {
        let rows = [Self.thread("p", children: 1)]
        let (model, told) = Self.model(rows)
        model.setExpanded("p", true)
        let id = ChannelsPanelModel.childrenID("p")
        #expect(model.lines.contains(.note(.init(id, PanelWords.loading, level: 2, loading: true))))
        model.show(Panel.entries, chosen: Self.app, open: nil, threads: Self.threads(rows), children: ["p": ThreadChildren(rows: nil, failed: .unreachable("gone"))])
        let failed = try #require(model.lines.compactMap { line in if case let .note(note) = line, note.id == id { note } else { nil } }.first)
        #expect(failed.words == SubThreadWords.cannotList && failed.failed && failed.level == 2 && failed.action == Said.tryAgain)
        model.press(failed)
        #expect(told.again == [.moreChildren("p")])
    }

    @Test func showMoreStandsUnderSubThreadsWhileMoreAreLeftToRead() throws {
        let rows = [Self.thread("p", children: 60)]
        let (model, told) = Self.model(rows, children: ["p": ThreadChildren(rows: [Self.thread("c1")], more: true)])
        model.setExpanded("p", true)
        #expect(model.said(under: "p") == ["Thread c1", SubThreadWords.showMore])
        let more = try #require(model.lines.compactMap { line in if case let .note(note) = line, note.press == .moreChildren("p") { note } else { nil } }.first)
        model.press(more)
        #expect(told.again == [.moreChildren("p")])
        model.show(Panel.entries, chosen: Self.app, open: nil, threads: Self.threads(rows), children: ["p": ThreadChildren(rows: [Self.thread("c1")], more: true, failed: .unreachable("gone"))])
        #expect(model.said(under: "p") == ["Thread c1", PanelWords.readFailed])
    }

    @Test func aSubThreadsOwnSubThreadsNestOneLevelFurtherAndNoDeeper() {
        let rows = [Self.thread("p", children: 1)]
        let children = ["p": ThreadChildren(rows: [Self.thread("c", children: 1)]), "c": ThreadChildren(rows: [Self.thread("g", children: 1)]), "g": ThreadChildren(rows: [Self.thread("x")])]
        let (model, _) = Self.model(rows, children: children)
        for id in ["p", "c", "g"] { model.setExpanded(id, true) }
        #expect(model.lines.map(\.id) == [Self.app, "p", "c", "g", Panel.web])
        #expect(model.lines.contains(.child(Self.thread("g", children: 1), channel: Self.app, parent: "c", level: 3)))
        #expect(model.listing == ["p", "c"], "what cannot show is not listed")
    }

    @Test func whichThreadsShowTheirSubThreadsIsKeptOnThisMac() {
        let defaults = Support.defaults(), rows = [Self.thread("p", children: 1)]
        let (model, _) = Self.model(rows, defaults: defaults)
        model.setExpanded("p", true)
        let (again, _) = Self.model(rows, children: ["p": ThreadChildren(rows: [Self.thread("c")])], defaults: defaults)
        #expect(again.isExpanded("p") && again.showsChildren == ["p"] && again.lines.map(\.id) == [Self.app, "p", "c", Panel.web] && again.listing == ["p"])
        again.setExpanded("p", false)
        #expect(Self.model(rows, defaults: defaults).0.showsChildren.isEmpty)
    }

    @Test func theArrowKeysShowAndPutAwaySubThreadsAndGoToWhatARowStandsUnder() {
        let rows = [Self.thread("p", children: 1), Self.thread("q")]
        let (model, told) = Self.model(rows, children: ["p": ThreadChildren(rows: [Self.thread("c")])])
        model.show(open: "p")
        model.fold(true)
        #expect(model.isExpanded("p") && told.chosen.isEmpty)
        model.fold(true)
        #expect(model.isExpanded("p") && told.chosen.isEmpty && told.opened.isEmpty, "→ on one shown open does nothing")
        model.show(open: "c")
        #expect(model.keyed == "c")
        model.fold(true)
        model.fold(false)
        #expect(told.opened == [.thread("p")], "← on a sub-thread goes to the thread it was started from")
        model.show(open: "p")
        model.fold(false)
        #expect(!model.isExpanded("p") && told.chosen.isEmpty)
        model.fold(false)
        #expect(told.chosen == [Self.app], "← on a thread that shows none goes to its channel")
        model.show(open: "q")
        model.fold(true)
        #expect(!model.isExpanded("q"))
    }

    @Test func aThreadPutAwayHoldingASubThreadThatNeedsThePersonCarriesTheDot() {
        let rows = [Self.thread("p", children: 1), Self.thread("r", children: 1)]
        let children = [
            "p": ThreadChildren(rows: [Self.thread("c", children: 1)]), "c": ThreadChildren(rows: [Self.thread("g", needsYou: true)]),
            "r": ThreadChildren(rows: [Self.thread("calm")]),
        ]
        let (model, _) = Self.model(rows, children: children)
        #expect(model.needing == ["p"], "one held under a sub-thread counts; one whose sub-threads need nothing does not")
        model.setExpanded("p", true)
        #expect(model.needing == ["c"], "shown open, its sub-thread put away carries it")
        model.setExpanded("c", true)
        #expect(model.needing.isEmpty)
        let (unread, _) = Self.model(rows)
        #expect(unread.needing.isEmpty, "sub-threads not held say nothing: no thread is asked for its own")
    }
}
