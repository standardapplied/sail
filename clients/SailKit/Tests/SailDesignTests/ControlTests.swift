import SailDesign
import SailVT
import Testing

/// What each control is in each state: the component sheet's fills, edges, labels, halos and
/// states, and the button's measures.
@Suite struct ControlTests {
    struct Wanted {
        let fill: Tint?
        let edge: Tint?
        let label: Tint
    }

    /// The six kinds at rest, hovered and pressed, as DESIGN-SYSTEM.md section 5's Button table draws them; the ink primary on
    /// `inverse` stepping to `inverse-hover` and `inverse-pressed`, in `on-inverse`.
    static func sheet(_ kind: ButtonKind, _ look: Look) -> [Wanted] {
        let field = look.field, hovered = look.field.over(look.fillHover), pressed = look.field.over(look.fillPressed), error = Tint(look.error)
        switch kind {
        case .primary:
            return [look.accent, look.accentHover, look.accentPressed].map { Wanted(fill: Tint($0), edge: nil, label: Tint(look.onAccent)) }
        case .inkPrimary:
            return [Tint(look.inverse), look.inverseHover, look.inversePressed].map { Wanted(fill: $0, edge: nil, label: Tint(look.onInverse)) }
        case .destructivePrimary:
            return [look.error, look.errorHover, look.errorPressed].map { Wanted(fill: Tint($0), edge: nil, label: Tint(look.onError)) }
        case .secondary:
            return [
                Wanted(fill: field, edge: look.separatorStrong, label: look.text), Wanted(fill: hovered, edge: look.separatorDashed, label: look.text),
                Wanted(fill: pressed, edge: look.separatorDashed, label: look.text),
            ]
        case .quiet:
            return [
                Wanted(fill: nil, edge: nil, label: look.textSecondary), Wanted(fill: look.fillHover, edge: nil, label: look.text),
                Wanted(fill: look.fillPressed, edge: nil, label: look.text),
            ]
        case .destructive:
            return [
                Wanted(fill: field, edge: look.separatorStrong, label: error), Wanted(fill: hovered, edge: error, label: error), Wanted(fill: pressed, edge: error, label: error),
            ]
        }
    }

    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func eachButtonKindAtRestHoveredAndPressedIsTheSheets(_ name: String, _ look: Look) {
        let states = [ButtonState(), ButtonState(hovered: true), ButtonState(hovered: true, pressed: true)]
        for kind in ButtonKind.allCases {
            for (state, wanted) in zip(states, Self.sheet(kind, look)) {
                let paint = ButtonPaint(kind, state, look: look)
                #expect(paint.fill == wanted.fill && paint.edge == wanted.edge && paint.label == wanted.label, "\(name) \(kind) \(state): \(paint)")
                #expect(paint.opacity == 1 && paint.halo == nil)
            }
        }
    }

    /// Disabled: a filled kind on `well-2` in `ink-3` at full strength (never a dimmed accent), every other kind dimmed to 45%;
    /// neither hover nor press shows; in flight neither does.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func disabledIgnoresHoverAndPressAndInFlightIgnoresPress(_ name: String, _ look: Look) {
        for kind in ButtonKind.allCases {
            let rest = ButtonPaint(kind, ButtonState(), look: look), filled = [ButtonKind.primary, .inkPrimary, .destructivePrimary].contains(kind)
            let disabled = ButtonPaint(kind, ButtonState(enabled: false, hovered: true, pressed: true, focused: true), look: look)
            #expect(kind.filled == filled, "\(kind) filled: \(kind.filled)")
            if filled {
                #expect(disabled.fill == look.fillWellStrong && disabled.label == look.textTertiary && disabled.opacity == 1, "\(name) \(kind) disabled")
            } else {
                #expect(disabled.fill == rest.fill && disabled.edge == rest.edge && disabled.label == rest.label && disabled.opacity == Look.dim, "\(name) \(kind) disabled")
            }
            #expect(disabled.halo == nil)
            let busy = ButtonPaint(kind, ButtonState(pressed: true, busy: true), look: look)
            #expect(busy.fill == rest.fill && busy.edge == rest.edge, "\(kind) in flight took the press")
            let pointed = ButtonPaint(kind, ButtonState(hovered: true, busy: true), look: look)
            #expect(pointed.fill == rest.fill && pointed.edge == rest.edge && pointed.label == rest.label, "\(kind) in flight answered the pointer")
        }
    }

    /// Focus on any button: a 1 pt gap in the ground, then the 2 pt ring in the accent, the edge unchanged.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func focusIsAGapAndTheAccentRing(_ name: String, _ look: Look) {
        for kind in ButtonKind.allCases {
            let paint = ButtonPaint(kind, ButtonState(focused: true), look: look)
            #expect(paint.halo == Halo(ring: Tint(look.accent), gap: Tint(look.canvas)), "\(name) \(kind)")
            #expect(paint.edge == ButtonPaint(kind, ButtonState(), look: look).edge)
            #expect(Halo.reach <= Look.controlRoom)
        }
    }

    @Test func aSpinnerOnAFillIsTheFillsLabelAndElsewhereInk() {
        let look = Look.dark
        #expect(ButtonPaint(.primary, ButtonState(busy: true), look: look).spinner == SpinnerInk(track: Tint(look.onAccent, alpha: 0.2), arc: Tint(look.onAccent)))
        #expect(ButtonPaint(.destructivePrimary, ButtonState(busy: true), look: look).spinner.arc == Tint(look.onError))
        #expect(ButtonPaint(.inkPrimary, ButtonState(busy: true), look: look).spinner == SpinnerInk(track: Tint(look.onInverse, alpha: 0.2), arc: Tint(look.onInverse)))
        #expect(ButtonPaint(.secondary, ButtonState(busy: true), look: look).spinner == SpinnerInk(track: look.separatorStrong, arc: look.text))
        #expect(SpinnerInk.working(look) == SpinnerInk(track: look.separatorStrong, arc: look.text), "a wait turns in the ink, as every state is")
    }

    @Test func sizesAreTheSheets() {
        let measures = ButtonSize.all.map { [$0.height, $0.padding, $0.radius] }
        #expect(measures == [[20, 6, 7], [28, 10, 7], [32, 14, 7], [36, 18, 7]])
        #expect(ButtonSize.small.height == FieldSize.small.height && ButtonSize.row.height == FieldSize.row.height, "a small button and a small field stand on one line, as a row's do")
        #expect([ButtonSize.small, .regular, .large, .row].map(\.label) == [TextStyle.small.weighted(.medium), .label, TextStyle.body.weighted(.medium), TextStyle.small.weighted(.medium)])
        #expect(ButtonSize.all.allSatisfy { $0.label.weight == .medium }, "a button's label is 500 at every size")
        #expect([ButtonSize.iconRow.side, ButtonSize.iconRow.icon, ButtonSize.iconBar.side, ButtonSize.iconBar.icon, ButtonSize.iconRail.side, ButtonSize.iconRail.icon] == [20, 14, 28, 16, 32, 17])
        #expect([ButtonSize.row, .small, .regular, .large].allSatisfy { $0.radius == Look.Corner.control }, "a row's ⋯ rounds as every button does")
        #expect(ButtonSize.regular.width(label: 40, mark: false, hint: nil) == 70)
        #expect(ButtonSize.regular.width(label: 40, mark: true, hint: nil) == 90)
        #expect(ButtonSize.small.width(label: 40, mark: false, hint: 7) == 77)
    }

    /// A field holding the keys is the one with the focus's edge, in every size, while the chat
    /// box's quiet edge stays a resting field's, so only the field typed into wears the focus.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func aFieldInFocusHasTheFocussEdge(_ name: String, _ look: Look) {
        for size in [FieldSize.regular, .small, .large, .row] {
            let paint = { (state: FieldState) in FieldPaint(size, state, look: look) }
            #expect(paint(FieldState(editing: true)).edge == look.focus, "\(name) \(size.height): the focused edge is not the focus")
            #expect(paint(FieldState()).edge != look.focus && paint(FieldState(hovered: true)).edge != look.focus, "\(name) \(size.height): a field without the keys wears the focus")
            #expect(paint(FieldState()).fill == look.field, "\(name) \(size.height): a field is not on the field's ground")
        }
        #expect(FieldPaint.quiet(look: look) != look.focus, "\(name): the chat box's quiet edge is the focus")
    }

    /// DESIGN-SYSTEM.md section 5's TextField table: rest on the field under `line-2`, hover `line-3`, focus the accent's edge and
    /// its 20% halo, error the danger's edge and, focused, its halo; disabled dims the box alone; read-only on the well with no edge.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func eachFieldStateIsTheSheets(_ name: String, _ look: Look) {
        let paint = { (state: FieldState) in FieldPaint(.regular, state, look: look) }
        let rest = paint(FieldState())
        #expect(rest.fill == look.field && rest.edge == look.separatorStrong && rest.halo == nil && rest.label == look.textSecondary)
        #expect(paint(FieldState(hovered: true)).edge == look.separatorDashed)
        let editing = paint(FieldState(hovered: true, editing: true))
        #expect(editing.edge == Tint(look.accent) && editing.halo == Tint(look.accent, alpha: 0.2) && editing.label == look.textSecondary)
        #expect(paint(FieldState(failed: true)).edge == Tint(look.error) && paint(FieldState(failed: true)).halo == nil)
        #expect(paint(FieldState(editing: true, failed: true)).edge == Tint(look.error) && paint(FieldState(editing: true, failed: true)).halo == Tint(look.error, alpha: 0.2))
        #expect(FieldPaint.quiet(look: look) == rest.edge, "\(name): the composer's quiet edge is not a resting field's")
        let disabled = paint(FieldState(enabled: false, hovered: true, editing: true))
        #expect(disabled.boxOpacity == 0.45 && disabled.edge == look.separatorStrong && disabled.halo == nil && disabled.label == look.textSecondary)
        let readOnly = paint(FieldState(readOnly: true))
        #expect(readOnly.fill == look.fillWell && readOnly.edge == nil && readOnly.halo == nil)
        #expect([FieldSize.regular.height, FieldSize.regular.inset] == [32, 10])
        #expect([FieldSize.small.height, FieldSize.small.inset] == [28, 8])
        #expect([FieldSize.large.height, FieldSize.large.inset] == [36, 10])
        #expect([FieldSize.row.height, FieldSize.row.inset] == [20, 6])
        #expect([FieldSize.regular, .small, .large, .row].map(\.text) == [.label, TextStyle.small.weighted(.medium), TextStyle.body.weighted(.medium), .label])
    }

    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func eachRunStateIsTheSheets(_ name: String, _ look: Look) {
        let working = look.text
        let dots: [RunState: Tint] = [
            .running: look.textTertiary, .starting: working, .stopping: working, .deleting: working, .creating: working, .stopped: look.textTertiary,
            .paused: look.textSecondary, .incomplete: Tint(look.error), .noTemplate: look.textSecondary, .building: working,
            .buildFailed: Tint(look.error), .notCreated: look.textTertiary, .error: Tint(look.error), .unknown: look.textTertiary, .ended: look.textTertiary,
        ]
        for state in RunState.allCases {
            let paint = RunPaint(state, look: look)
            let failed = state == .incomplete || state == .buildFailed || state == .error
            #expect(paint.square == dots[state], "\(name) \(state)'s square")
            #expect(paint.text == (failed ? Tint(look.error) : look.textTertiary), "\(name) \(state)'s label")
            #expect(state.failed == failed && state.said == (state == .running ? nil : state.label), "\(name) \(state) said")
            #expect(paint.hollow == (state == .running))
            #expect(state.pulses == [.starting, .stopping, .deleting, .creating, .building].contains(state))
        }
        #expect(RunState.allCases.map(\.label) == [
            "Running", "Starting", "Stopping", "Deleting", "Creating", "Stopped", "Paused", "Not whole", "No template", "Building", "Build failed", "Not created", "Error", "Unknown", "Ended",
        ])
    }

    /// The measures the sheet sets that no other test pins: the field's gap, inset and mark, the halo, the icons, the inner corners, the eyebrow's
    /// tracking, the timings, and the destructive spinner's track.
    @Test func metricsAreTheSheets() {
        #expect(Look.hairline == 1 && Look.controlRoom == 4)
        #expect(Halo.width == 2 && Halo.gapWidth == 1 && Halo.reach == 3 && FieldPaint.haloWidth == 2)
        #expect([FieldSize.gap, FieldSize.mark, FieldSize.regular.textInset, FieldSize.small.textInset] == [6, 14, 11, 9])
        #expect([ButtonSize.mark, ButtonSize.markGap, ButtonSize.hintGap, ButtonSize.icon] == [14, 6, 8, 15])
        #expect(ButtonSize.hintOpacity == 0.7)
        #expect(Look.Timing.turn == 0.7 && Look.Timing.pulse == 1.2 && Look.Timing.skeletonDelay == 0.15)
        for look in [Look.light, Look.dark] {
            #expect(ButtonPaint(.destructivePrimary, ButtonState(busy: true), look: look).spinner == SpinnerInk(track: Tint(look.onError, alpha: 0.2), arc: Tint(look.onError)))
        }
    }

    /// Each mono label's baseline where the design's DOM puts it: an eyebrow 8 under its line's
    /// top, a keycap's at 12, a
    /// hint (the font's own line height) at 16.5 in a 26 pt button; and a 16.8 pt help line's
    /// extra height split above and below.
    @Test func monoLabelsSitOnTheDesignsBaselines() {
        #expect(TextLine.baseline(top: 0, points: 10, lineHeight: 10) == 8)
        #expect(TextLine.baseline(top: 1 + 3, points: 10, lineHeight: 10) == 12)
        #expect(TextLine.baseline(top: (26 - 13) / 2, points: 10) == 16.5)
        #expect(TextLine.baseline(top: 0, points: 10, lineHeight: 14) == 10, "a positive half-leading of .5 is rounded down")
        #expect(TextLine.monoAscent == 1.02 && TextLine.monoDescent == 0.30 && TextLine.height(points: 10) == 13)
        #expect(abs(TextLine.centring(lineHeight: 16.8, ascent: 11.6, descent: 2.9) - 1.9) < 1e-9)
        #expect(abs(TextLine.centring(lineHeight: 20, ascent: 11.6, descent: 2.9) - 3.1) < 1e-9, "the leading's upper half, rounded down, is 2 pt here")
        #expect(TextLine.snapped(11.5, scale: 1) == 11 && TextLine.snapped(11.5, scale: 2) == 11.5 && TextLine.snapped(13, scale: 1) == 13)
    }

    /// A button in flight that holds the keys still shows where they are.
    @Test func aBusyFocusedButtonShowsItsHalo() {
        for kind in ButtonKind.allCases {
            #expect(ButtonPaint(kind, ButtonState(focused: true, busy: true), look: .light).halo != nil, "\(kind)")
        }
    }

    /// An age as the frames write it ("listed 4 min ago"), the same wherever the app says one.
    @Test func anAgeIsSaidAsTheFramesWriteIt() {
        let ages: [Double] = [-5, 0.4, 1, 59.9, 60, 240, 3599, 3600, 7300, 86400, 200_000]
        #expect(ages.map(Ago.said) == ["just now", "just now", "1 s ago", "59 s ago", "1 min ago", "4 min ago", "59 min ago", "1 h ago", "2 h ago", "1 d ago", "2 d ago"])
        #expect(ages.map(Ago.span) == ["0 s", "0 s", "1 s", "59 s", "1 min", "4 min", "59 min", "1 h", "2 h", "1 d", "2 d"], "a length of time is said in the same units, once")
    }

    /// The quiet scroller is Mast's terminal scrollbar in points: a 12 pt track inset 4 pt, a
    /// 6 pt thumb in 3 pt corners 3 pt from the edge, the text ink at 35 %, 55 % hovered or dragged.
    @Test(arguments: [Look.light, .dark])
    func theScrollerIsMastsTerminalScrollbar(_ look: Look) {
        #expect(ScrollerStyle.track == 12 && ScrollerStyle.inset == 4 && ScrollerStyle.thumb == 6 && ScrollerStyle.radius == 3 && ScrollerStyle.edge == 3)
        #expect(ScrollerStyle.ink(look, active: false) == Tint(look.text.rgb, alpha: 0.35))
        #expect(ScrollerStyle.ink(look, active: true) == Tint(look.text.rgb, alpha: 0.55))
    }
}
