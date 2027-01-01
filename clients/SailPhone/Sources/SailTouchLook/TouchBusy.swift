import SailDesign
import SwiftUI

/// The phone's one spinner (DESIGN-SYSTEM.md sections 3.6 rule 3 and 3.7, Loading): work under way in a control, as the Mac draws
/// it, a ring and a quarter arc turning once in ``Look/Timing/turn``, still where motion is reduced; what stood in its place
/// (`instead`, an icon, or nothing) for ``Look/Timing/skeletonDelay`` first, so a fast act shows none. It turns only while it is on
/// screen and the app is in front. The system's `ProgressView` is not used.
///
/// It takes the working ink; `tinted`, the tint of what holds it (a button's own ink, as ``CardButtonStyle`` tints its label), the
/// ring that ink at the halo's strength, as the Mac's filled buttons draw theirs.
public struct TouchBusyMark: View {
    /// Its side in a bar, in a symbol's place: the bar's glyph box. In a control, a row or beside words it is ``ButtonSize/mark``.
    public static let bar = TouchIcon.barBox

    let instead: LineIcon?
    let side: Double
    let tinted: Bool
    /// What stands in its place until it shows, where that is not one of the design's line icons (a field's symbol).
    private var standIn: AnyView?
    @State private var late = false

    public init(instead: LineIcon? = nil, side: Double = ButtonSize.mark, tinted: Bool = false) {
        self.instead = instead
        self.side = side
        self.tinted = tinted
    }

    /// A mark of `side` standing as `instead` until it shows: a field's lens, say.
    public init(side: Double, tinted: Bool = false, @ViewBuilder standingAs instead: () -> some View) {
        self.instead = nil
        self.side = side
        self.tinted = tinted
        standIn = AnyView(instead())
    }

    public var body: some View {
        ZStack {
            if late {
                BusyRing(side: side, tinted: tinted)
            } else if let instead {
                LineIconView(icon: instead, size: side)
            } else if let standIn {
                standIn
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
        .task { late = await TouchWait.pastQuiet() }
    }
}

/// The spinner as it is drawn: the ring, and the arc turning on it while it may (``TouchLoop``).
private struct BusyRing: View {
    let side: Double
    let tinted: Bool
    @State private var turned = false
    @Environment(\.look) private var look

    var body: some View {
        let width = LineIcon.width * side / LineIcon.side
        ZStack {
            Circle().stroke(tinted ? AnyShapeStyle(.tint.opacity(Look.halo)) : AnyShapeStyle(Color(SpinnerInk.working(look).track)), lineWidth: width)
            Circle()
                .trim(from: 0, to: 1 / 4)
                .stroke(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(SpinnerInk.working(look).arc)), style: StrokeStyle(lineWidth: width, lineCap: .round))
                .animation(turned ? TouchMotion.turn(reduced: false) : nil) { $0.rotationEffect(.degrees(turned ? 360 : 0)) }
        }
        .frame(width: side, height: side)
        .loops(true) { turned = $0 }
    }
}

public extension View {
    /// Work under way in this view's place (an icon in a bar, a card row's glyph, a disc's check): while `busy`, after
    /// ``Look/Timing/skeletonDelay``, the spinner of `side` stands where this did, this view's own room held so nothing beside it
    /// moves. What says the work to VoiceOver is the caller's.
    func busy(_ busy: Bool, side: Double = ButtonSize.mark, tinted: Bool = false) -> some View {
        BusyInPlace(busy: busy, side: side, tinted: tinted) { self }
    }
}

private struct BusyInPlace<Icon: View>: View {
    let busy: Bool
    let side: Double
    let tinted: Bool
    @ViewBuilder let icon: () -> Icon
    @State private var late = false

    var body: some View {
        icon()
            .opacity(busy && late ? 0 : 1)
            .overlay { if busy, late { BusyRing(side: side, tinted: tinted).accessibilityHidden(true) } }
            .task(id: busy) {
                late = false
                if busy { late = await TouchWait.pastQuiet() }
            }
    }
}

/// Work under way said in words, the spinner before them: "Checking", "Starting the thread". The words take the style and ink of
/// where they stand; the spinner's place is held from the start, so the words do not move as it shows. VoiceOver hears the words.
public struct TouchBusyLine: View {
    let words: String

    /// The gap between the spinner and its words.
    public static let gap = Look.Space.s

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        HStack(spacing: Self.gap) {
            TouchBusyMark()
            Text(words)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words)
    }
}

/// A button's words with its busy state in place: while what it sent is on its way, the spinner before the words that say the
/// work ("Saving"), in the ink its button gives it (``CardButtonStyle`` and the row's style tint what they hold). It stands as wide
/// as the wider of its two lines, so the button does not change width as it turns busy and back; one fades into the other. The spinner
/// stands in a control's mark (``ButtonSize/mark``), shows after ``Look/Timing/skeletonDelay`` and turns only while busy. VoiceOver
/// hears the line shown.
public struct BusyLabel: View {
    let words: String
    let busy: Bool
    let busyWords: String

    /// The gap between the spinner and its words.
    public static let spinnerGap = TouchBusyLine.gap

    public init(_ words: String, busy: Bool, saying busyWords: String? = nil) {
        self.words = words
        self.busy = busy
        self.busyWords = busyWords ?? words
    }

    public var body: some View {
        ZStack {
            Text(words).lineLimit(1).fixedSize().opacity(busy ? 0 : 1)
            HStack(spacing: Self.spinnerGap) {
                ZStack { if busy { TouchBusyMark(tinted: true) } }
                    .frame(width: ButtonSize.mark, height: ButtonSize.mark)
                Text(busyWords).lineLimit(1).fixedSize()
            }
            .opacity(busy ? 1 : 0)
        }
        .fades(on: busy)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(busy ? busyWords : words)
    }
}
