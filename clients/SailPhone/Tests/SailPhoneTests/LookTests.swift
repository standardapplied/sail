import SailTouchLook
import SailDesign
import SwiftUI
import Testing

struct LookTests {
    @Test func theWorkingMarkTurnsOnlyInSightAndNeverUnderReduceMotion() {
        #expect(StatusGlyphView.turns(.working, seen: true, reduceMotion: false))
        #expect(!StatusGlyphView.turns(.working, seen: false, reduceMotion: false), "the drawer shut: it stands still")
        #expect(!StatusGlyphView.turns(.working, seen: true, reduceMotion: true))
        #expect(!StatusGlyphView.turns(.needsYou, seen: true, reduceMotion: false))
    }

    @Test func thePhonesDisplayStepIsTheDrawingsTwentyEight() {
        #expect(TouchScale.display == 28)
        #expect(TouchScale.display > TouchScale.points(TextStyle<TextFace.Serif>.title.size))
    }

    @Test func theAppearanceChoosesTheLook() {
        #expect(!look(for: .light, contrast: .standard).isDark)
        #expect(look(for: .dark, contrast: .standard).isDark)
    }

    @Test func increaseContrastStrengthensTheLines() {
        let plain = look(for: .dark, contrast: .standard)
        let stronger = look(for: .dark, contrast: .increased)
        #expect(stronger.increasedContrast)
        #expect(stronger.separator.alpha > plain.separator.alpha)
    }

    @Test func aTokenKeepsItsOpacityAsAColour() {
        let tint = Tint(0x336699, alpha: 0.5)
        #expect(Color(tint) == Color(.sRGB, red: 0x33 / 255.0, green: 0x66 / 255.0, blue: 0x99 / 255.0, opacity: 0.5))
    }

    @Test func theBodyIsSetAtThePhonesOwnStep() {
        #expect(TouchScale.points(TextStyle<TextFace.Sans>.body.size) == 15)
    }
}
