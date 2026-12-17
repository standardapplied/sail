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

    static let failure = Kit.RowNote("Sail could not reach the control plane: The network connection was lost.", level: 0, failed: true, action: "Try again", identifier: "reach") {}

    @Test func aLongFailureWrapsAtTheSidePanelsLeastWidth() {
        #expect(Self.height(Self.failure, width: 200) > ListRowMeasure.twoLine, "the words and their remedy were held to fewer lines than they take")
        #expect(Self.height(Self.failure, width: 900) == ListRowMeasure.oneLine, "a note that fits on one line took more")
    }

    @Test func aShortFailureKeepsOneLine() {
        let short = Kit.RowNote("Not sent.", level: 0, failed: true, action: "Try again", identifier: "short") {}
        #expect(Self.height(short, width: 200) == ListRowMeasure.oneLine)
    }
}
