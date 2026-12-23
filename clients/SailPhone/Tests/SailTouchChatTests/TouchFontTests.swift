import CoreText
import SailDesign
import SailTouchLook
import Testing
import UIKit

@Suite("The design's faces on the phone")
struct TouchFontTests {
    @Test("words are set at the size asked, strong in the semibold, a mention at least the medium, code at the design's step under the body")
    func words() {
        let words = TouchWords(.body, size: 17)
        #expect(CTFontGetSize(words.sans()) == 17)
        #expect(abs(Double(CTFontGetSize(words.code())) - 17 * TextStyle<TextFace.Mono>.code.size / TextStyle<TextFace.Sans>.body.size) < 0.001)
        #expect(words.ui(strong: true).fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(!words.ui().fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(words.ui(emphasis: true).fontDescriptor.symbolicTraits.contains(.traitItalic))
        let heading = TouchWords(.body.weighted(.semibold), size: 17)
        #expect(heading.ui().fontName == words.ui(strong: true).fontName)
        #expect(words.ui(mention: true).fontName == TouchWords(.label, size: 17).ui().fontName)
    }

    @Test("a font is one object to CoreText and to UIKit, at the size it was made")
    func bridge() {
        let made = TouchFont.mono(.code, size: 19)
        #expect(TouchFont.ui(made).pointSize == 19)
        #expect(TouchFont.ui(TouchFont.serif(.title, size: 31)).pointSize == 31)
    }

    @Test("a design size follows Dynamic Type from the phone's scale")
    func scale() {
        let normal = UITraitCollection(preferredContentSizeCategory: .large), big = UITraitCollection(preferredContentSizeCategory: .accessibilityLarge)
        #expect(abs(TouchScale.scaled(13, traits: normal) - 15) < 0.01)
        #expect(TouchScale.scaled(13, traits: big) > TouchScale.scaled(13, traits: normal))
    }
}
