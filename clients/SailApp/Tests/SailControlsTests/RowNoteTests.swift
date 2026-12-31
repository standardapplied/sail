import AppKit
@testable import SailControls
import SailDesign
import SwiftUI
import Testing

/// A side panel's row note never cuts its words: where they and their remedy do not fit on one line, the words wrap and the
/// remedy goes under them. No window is ordered in.
@MainActor
@Suite struct RowNoteTests {
    static func height(_ note: Kit.RowNote, width: Double) -> Double {
        Double(NSHostingController(rootView: note).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    static let failure = Kit.RowNote("Sail could not reach the server: The network connection was lost.", level: 0, failed: true, action: "Try again", identifier: "reach") {}

    @Test func aLongFailureWrapsAtTheSidePanelsLeastWidth() {
        #expect(Self.height(Self.failure, width: 200) > ListRowMeasure.twoLine, "the words and their remedy were held to fewer lines than they take")
        #expect(Self.height(Self.failure, width: 900) == ListRowMeasure.oneLine, "a note that fits on one line took more")
    }

    @Test func aShortFailureKeepsOneLine() {
        let short = Kit.RowNote("Not sent.", level: 0, failed: true, action: "Try again", identifier: "short") {}
        #expect(Self.height(short, width: 200) == ListRowMeasure.oneLine)
    }

    /// Why something did not take stands on one line with its Dismiss where both fit, and wraps over it where they do not; what to do
    /// about it takes the whole width under them, Dismiss on a line of its own.
    @Test func aRefusalKeepsItsWordsWholeOverItsDismiss() {
        let short = Kit.RowNote(refused: "Not started.", level: 0, identifier: "short") {}
        #expect(Self.height(short, width: 220) == ListRowMeasure.oneLine)
        let long = Kit.RowNote(refused: "You have 4 sandboxes running, in ZFS pool and Docs for the release.", level: 0, identifier: "long") {}
        #expect(Self.height(long, width: 220) > ListRowMeasure.twoLine)
        let mended = Kit.RowNote(refused: "Not started.", remedy: "Stop one first.", level: 0, identifier: "mended") {}
        #expect(Self.height(mended, width: 900) > ListRowMeasure.oneLine)
        let longer = Kit.RowNote(refused: "Not started.", remedy: "Stop one in its thread first.", level: 0, identifier: "longer") {}
        #expect(Self.height(longer, width: 220) == Self.height(mended, width: 220), "what to do about it wrapped beside Dismiss")
    }
}
