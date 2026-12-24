import SailDesign
import SailTouchLook
import Testing
import UIKit

/// The bar's one rule: every glyph we draw in a navigation or tool bar stands in one box, its stroke the bar's.
struct BarIconTests {
    @Test func eachShapeIsDrawnAtTheSizeThatFillsTheBox() {
        #expect(BarSymbolShape.square.points == TouchIcon.bar.rawValue)
        #expect(BarSymbolShape.wide.points == TouchIcon.barWide)
        #expect(BarSymbolShape.tall.points == TouchIcon.barTall.rawValue)
        #expect(BarSymbol.back.shape == .tall)
        #expect(TouchIcon.barWide < TouchIcon.bar.rawValue)
        #expect(BarSymbolShape.square.weight == TouchIcon.barWeight && BarSymbolShape.tall.weight == TouchIcon.barWeight)
        #expect(BarSymbolShape.wide.weight == TouchIcon.barWideWeight)
        #expect(BarSymbol.keyboard.shape == .wide && BarSymbol.hideKeyboard.shape == .wide)
        #expect(BarSymbol.newThread.shape == .square && BarSymbol.more.shape == .square)
    }

    @Test(arguments: BarSymbol.allCases) func everyBarSymbolStandsInTheBox(symbol: BarSymbol) throws {
        let drawn = try #require(symbol.uiImage)
        let longer = Self.inkLongerSide(drawn)
        #expect(abs(longer - TouchIcon.barBox) <= 1.5, "\(symbol.rawValue) is \(longer) on its longer side")
    }

    @Test(arguments: [LineIcon.menu, .plus]) func theLineIconsStandInsideTheBox(icon: LineIcon) {
        let points = icon.strokes.flatMap { stroke -> [LineIcon.Point] in
            if case let .lines(points, _) = stroke { points } else { [] }
        }
        let units = max(points.map(\.x).max()! - points.map(\.x).min()!, points.map(\.y).max()! - points.map(\.y).min()!) + LineIcon.width
        let longer = units * TouchIcon.barLine / LineIcon.side
        #expect(longer <= TouchIcon.barBox)
        #expect(longer >= TouchIcon.barBox - 3)
    }

    /// The longer side, in points, of what the image inks.
    private static func inkLongerSide(_ image: UIImage) -> Double {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let drawn = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }
        guard let cg = drawn.cgImage, let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return 0 }
        let (width, height, row, step) = (cg.width, cg.height, cg.bytesPerRow, cg.bitsPerPixel / 8)
        var (minX, maxX, minY, maxY) = (width, -1, height, -1)
        for y in 0 ..< height {
            for x in 0 ..< width where bytes[y * row + x * step + 3] > 76 {
                (minX, maxX, minY, maxY) = (min(minX, x), max(maxX, x), min(minY, y), max(maxY, y))
            }
        }
        guard maxX >= minX else { return 0 }
        return Double(max(maxX - minX + 1, maxY - minY + 1)) / 3
    }
}
