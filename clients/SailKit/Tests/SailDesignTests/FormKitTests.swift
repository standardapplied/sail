import SailDesign
import Testing

/// The form kit's tokens (DESIGN-SYSTEM.md sections 3.2 and 5): a switch is ink in both looks and never flare, its focus the ink's
/// ring, dimmed and still while off; a text area's text stands where a one-line field's does.
@Suite struct FormKitTests {
    @Test func aSwitchIsInkAndNeverFlare() {
        for look in [Look.light, .dark] {
            let on = SwitchPaint(on: true, ButtonState(), look: look), off = SwitchPaint(on: false, ButtonState(), look: look)
            #expect(on.track == Tint(look.inverse) && on.thumb == Tint(look.onInverse) && on.edge == nil)
            #expect(off.track == look.fillWellStrong && off.thumb == look.textTertiary && off.edge == look.separatorStrong)
            for paint in [on, off] {
                #expect(paint.track.rgb != look.accent && paint.thumb.rgb != look.accent && paint.halo == nil && paint.opacity == 1)
            }
            #expect(SwitchPaint(on: true, ButtonState(hovered: true), look: look).track == look.inverseHover)
            #expect(SwitchPaint(on: false, ButtonState(hovered: true), look: look).edge == look.separatorDashed)
            #expect(SwitchPaint(on: true, ButtonState(focused: true), look: look).halo?.ring == look.focus)
            let disabled = SwitchPaint(on: true, ButtonState(enabled: false, hovered: true, focused: true), look: look)
            #expect(disabled.opacity == Look.dim && disabled.track == Tint(look.inverse) && disabled.halo == nil, "off: dimmed, no hover, no ring")
        }
    }

    @Test func aSwitchsThumbStandsInsideItsTrackAtBothEnds() {
        #expect(SwitchMeasure.thumb + 2 * SwitchMeasure.inset == SwitchMeasure.track.height)
        #expect(SwitchMeasure.inset + SwitchMeasure.travel + SwitchMeasure.thumb + SwitchMeasure.inset == SwitchMeasure.track.width)
    }

    @Test func aTextAreasTextStandsWhereAOneLineFieldsDoes() {
        for size in [FieldSize.small, .regular, .large] {
            #expect(2 * FormMeasure.areaInset(size) + size.text.lineHeight == size.height)
        }
        #expect(FormMeasure.areaLines.least < FormMeasure.areaLines.most && FormMeasure.column == Look.readableWidth)
    }
}
