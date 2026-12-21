import SailSurface
import SailVT
import UIKit

/// A link in the terminal: a program's own (OSC 8) to a web address, or a web address in its text (``TerminalURL``), opened in the
/// browser by a tap, across every row its line is soft-wrapped over.
extension TerminalView {
    /// The text of the line holding row `y`, the rows it is soft-wrapped across joined into one, the cell each character starts at
    /// with its width, and whether the screen's edge cuts it: its start above the screen, its end below.
    func lineText(_ y: Int) -> (text: String, starts: [(cell: CellPoint, width: Int)], cut: (start: Bool, end: Bool))? {
        guard let rows = lastFrame?.rows, rows.indices.contains(y) else { return nil }
        var first = y, last = y
        while first > 0, rows[first - 1].wrapped {
            first -= 1
        }
        while last < rows.count - 1, rows[last].wrapped {
            last += 1
        }
        var text = "", starts: [(cell: CellPoint, width: Int)] = []
        for row in first ... last {
            for (x, cell) in rows[row].cells.enumerated() {
                switch cell.width {
                case .spacerTail, .spacerHead: continue
                case .narrow, .wide:
                    let grapheme = cell.grapheme.isEmpty ? " " : cell.grapheme
                    for character in grapheme {
                        text.append(character)
                        starts.append((CellPoint(x: x, y: row), cell.width == .wide ? 2 : 1))
                    }
                }
            }
        }
        return (text, starts, (first == 0 && rows[first].continues, last == rows.count - 1 && rows[last].wrapped))
    }

    /// The web address under `point` of the view, nil where there is none, or in a word the screen's edge cuts, as what is left
    /// of it is not it.
    func linkURL(at point: CGPoint) -> URL? {
        guard let grid = lastFrame?.size else { return nil }
        return linkURL(at: cell(at: point, in: grid))
    }

    func linkURL(at cell: CellPoint) -> URL? {
        guard let (text, starts, cut) = lineText(cell.y),
              let index = starts.lastIndex(where: { $0.cell.y < cell.y || $0.cell.y == cell.y && $0.cell.x <= cell.x }) else { return nil }
        let cells = starts.map(\.cell)
        let found: (range: Range<Int>, url: URL)?
        if let screen = link?.screen, case let address?? = screen.hyperlinks(at: [cells[index]]).first, let url = URL(string: address), TerminalURL.opens(url) {
            let addresses = screen.hyperlinks(at: cells)
            let start = addresses[..<index].lastIndex { $0 != address }.map { $0 + 1 } ?? 0
            let end = addresses[index...].firstIndex { $0 != address } ?? addresses.count
            found = (start ..< end, url)
        } else if let url = TerminalURL.find(in: text, at: index + 1) {
            found = (url.range, url.url)
        } else {
            found = nil
        }
        guard let (range, url) = found, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= starts.count else { return nil }
        let characters = Array(text)
        if cut.start, !characters[..<range.lowerBound].contains(where: \.isWhitespace) { return nil }
        if cut.end, !characters[range.upperBound...].contains(where: \.isWhitespace) { return nil }
        return url
    }
}
