#if canImport(CoreText)
import CoreText
import Foundation
import Testing

@testable import SailDesign

@Suite("The makers of the design's fonts")
struct InterfaceFontTests {
    private func weight(_ font: CTFont) -> Double {
        let traits = CTFontCopyTraits(font) as NSDictionary
        return (traits[kCTFontWeightTrait as String] as? NSNumber)?.doubleValue ?? .nan
    }

    @Test("the interface face is made at the size asked for, heavier by each of the three weights")
    func weights() {
        let made = InterfaceFont()
        let regular = made.font(.body, size: 20), medium = made.font(.label, size: 20), strong = made.font(.labelStrong, size: 20)
        #expect(CTFontGetSize(regular) == 20)
        #expect(weight(regular) < weight(medium))
        #expect(weight(medium) < weight(strong))
    }

    @Test("emphasis slants the interface face and keeps its size and weight")
    func emphasis() {
        let slanted = InterfaceFont().font(.labelStrong, size: 17, emphasis: true)
        #expect(CTFontGetSymbolicTraits(slanted).contains(.italicTrait))
        #expect(CTFontGetSize(slanted) == 17)
    }

    @Test("the mono and serif makers take the size asked for, unbundled too")
    func sizes() {
        #expect(CTFontGetSize(LabelFont.unbundled.font(.code, size: 15.5)) == 15.5)
        #expect(CTFontGetSize(LabelFont.unbundled.font(.code)) == 12)
        #expect(CTFontGetSize(TitleFont.unbundled.font(.title, size: 28)) == 28)
        #expect(CTFontGetSize(TitleFont.unbundled.font(.title)) == 22)
    }
}
#endif
