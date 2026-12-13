import AppKit
@testable import SailControls
import SailKitTestSupport
import SailLook
import Testing

/// A label and its value on one line, laid out offscreen by its own arithmetic (no window): rows of a group share one label
/// column, so their values start at one x; a value that does not fit is cut within the row, said whole on hover; one with no
/// label takes the row; right to left, it is mirrored; VoiceOver hears both as one text.
@MainActor @Suite struct LabelValueRowTests {
    init() {
        ExitWatch.install()
    }

    static func row(_ label: String?, _ value: String, mono: LabelFont? = nil, width: Double = 400, column: Double) -> LabelValueRow {
        let row = LabelValueRow(label: label, value: value, mono: mono, look: .light)
        row.labelColumn = column
        row.frame = NSRect(x: 0, y: 0, width: width, height: LabelValueMeasure.height)
        row.layout()
        return row
    }

    @Test func rowsOfAGroupStartTheirValuesAtOneX() {
        let labels = ["CPU", "Memory", "Saved by"], column = LabelValueRow.labelColumn(for: labels, width: 400)
        let rows = labels.map { Self.row($0, "4 cores", column: column) }
        let starts = Set(rows.map { Double($0.value.frame.minX) })
        #expect(starts == [column + LabelValueMeasure.gap], "values start at \(starts)")
        for row in rows {
            #expect(Double(row.label.frame.width) <= column && row.label.frame.minX == 0, "\(row.label.stringValue) at \(row.label.frame)")
            #expect(Double(row.label.frame.width) >= Double(ceil(row.label.cell?.cellSize.width ?? 0)), "\(row.label.stringValue) is cut in a column made for it")
        }
    }

    @Test func aLabelColumnIsAtMostItsShareOfTheRow() {
        #expect(LabelValueRow.labelColumn(for: [String(repeating: "label ", count: 30)], width: 400) == (400 * LabelValueMeasure.labelMost).rounded(.down))
    }

    @Test func aLongValueIsCutWithinTheRowAndSaidWholeOnHover() throws {
        let address = "github.com/acme/" + String(repeating: "billing-and-invoicing-", count: 8)
        let row = Self.row("billing", address, mono: try ControlsTests.mono(), width: 300, column: 60)
        #expect(Double(row.value.frame.maxX) <= 300, "the value runs to \(row.value.frame.maxX)")
        #expect(row.value.tip == address)
        #expect(row.accessibilityLabel() == "billing, " + address)
    }

    @Test func withNoLabelTheValueTakesTheRow() {
        let row = Self.row(nil, "Claude Code", column: 80)
        #expect(row.label.isHidden && row.value.frame.minX == 0)
        #expect(row.accessibilityLabel() == "Claude Code")
    }

    @Test func rightToLeftItIsMirrored() {
        let row = LabelValueRow(label: "CPU", value: "4 cores", look: .light)
        row.userInterfaceLayoutDirection = .rightToLeft
        row.labelColumn = 80
        row.frame = NSRect(x: 0, y: 0, width: 400, height: LabelValueMeasure.height)
        row.layout()
        #expect(row.label.frame.maxX == 400, "the label ends at \(row.label.frame.maxX)")
        #expect(Double(row.value.frame.maxX) == 400 - 80 - LabelValueMeasure.gap, "the value ends at \(row.value.frame.maxX)")
    }
}
