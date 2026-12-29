import AppKit
import SailLook
import SwiftUI

extension Kit {
    /// Sail's mark in a SwiftUI view (``BrandMark``, drawn by Core Animation, so its drawing costs no view a frame): still on its
    /// tile, or drawing itself, the loader of a wait that owns a surface (``Kit/MarkLoader``). Drawing, it moves only while its
    /// window can be seen and holds still, whole, where motion is reduced. Drawn offscreen (a sheet's still frame), where no
    /// AppKit view draws, it stands whole. VoiceOver hears `said`.
    public struct Mark: View {
        public enum Kind: Equatable, Sendable {
            case still, drawing
        }

        let kind: Kind
        let side: Double
        let said: String
        @Environment(\.look) private var look
        @Environment(\.drawsOffscreen) private var offscreen

        public init(_ kind: Kind, side: Double = BrandGlyph.side, said: String) {
            self.kind = kind
            self.side = side
            self.said = said
        }

        public var body: some View {
            Group {
                if offscreen { Whole(kind: kind, look: look) } else { Hosted(kind: kind, side: side, look: look) }
            }
            .frame(width: side, height: side)
            .accessibilityElement()
            .accessibilityLabel(said)
        }
    }

    /// The mark's AppKit view, in the look around it.
    private struct Hosted: NSViewRepresentable {
        let kind: Mark.Kind
        let side: Double
        let look: Look

        func makeNSView(context _: Context) -> BrandMark {
            let mark = BrandMark(kind == .still ? .still : .drawing(label: nil), side: side, look: look)
            mark.setAccessibilityElement(false)
            return mark
        }

        func updateNSView(_ mark: BrandMark, context _: Context) {
            if mark.look != look { mark.look = look }
        }
    }

    /// The mark whole and still, as ``BrandMark`` paints it: the sigma and the short line in flare, on its tile where still.
    private struct Whole: View {
        let kind: Mark.Kind
        let look: Look

        var body: some View {
            Canvas { context, size in
                let still = kind == .still, side = Double(size.width)
                let unit = side / (still ? BrandGlyph.tileBox : BrandGlyph.box), inset = still ? (BrandGlyph.tileBox - BrandGlyph.box) / 2 : 0
                func path(_ points: [LineIcon.Point]) -> Path {
                    var path = Path()
                    path.addLines(points.map { CGPoint(x: ($0.x + inset) * unit, y: ($0.y + inset) * unit) })
                    return path
                }
                if still {
                    let tile = Path(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerSize: BrandMark.tileCorner(side: side))
                    context.fill(tile, with: .color(Color(look.inverse)))
                }
                context.stroke(
                    path(BrandGlyph.sigma), with: .color(still ? Color(look.onInverse) : Color(look.textSecondary)),
                    style: StrokeStyle(lineWidth: BrandGlyph.sigmaStroke * unit, lineCap: .round, lineJoin: .round)
                )
                context.stroke(
                    path(BrandGlyph.line), with: .color(Color(Look.flare)), style: StrokeStyle(lineWidth: BrandGlyph.lineStroke * unit, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }

    /// A wait that owns a whole surface and has no shape to draw (DESIGN-SYSTEM.md section 3.7, "when the mark is the loader"):
    /// the app's own launch; a computer, sandbox or template starting, opening or being built. Sail's mark drawing itself at 44,
    /// alone and centred in the room it is given, with one `small` `ink-3` line under it saying what is `starting`. It follows
    /// the loading rules (``Loading``): nothing for ``Look/Timing/skeletonDelay``, so a fast start flashes nothing; then the mark
    /// and its line, fading in over `fast`; from ``Look/Timing/slowSaid`` a second line saying what it waits on (`waitsOn`),
    /// announced once. It fades out over `fast` as it leaves, while the content taking its place fades in
    /// (``Kit/arrival(_:)``, told by `shown` that it showed). Never for a list, a page or a button (those take ``Kit/Loader`` and
    /// ``Kit/Spinner``), and never two on screen. `standing`: the stage a kit sheet shows it at, its clock stopped; the app never
    /// sets it. AppKit's is ``MarkLoader``.
    public struct MarkLoader: View {
        let starting: String
        let waitsOn: String
        let identifier: String
        let standing: LoadingStage?
        let shown: (() -> Void)?
        @State private var stage = LoadingStage.quiet
        @Environment(\.look) private var look

        public init(_ starting: String, waitsOn: String, identifier: String, standing: LoadingStage? = nil, shown: (() -> Void)? = nil) {
            self.starting = starting
            self.waitsOn = waitsOn
            self.identifier = identifier
            self.standing = standing
            self.shown = shown
        }

        private var showing: LoadingStage {
            standing ?? stage
        }

        public var body: some View {
            VStack(spacing: Look.Space.l) {
                Kit.Mark(.drawing, said: starting)
                VStack(spacing: 0) {
                    Text(starting)
                        .font(.interface(.small))
                        .foregroundStyle(Color(look.textTertiary))
                        .lineLimit(1)
                        .frame(height: TextStyle<TextFace.Sans>.small.lineHeight)
                    if showing == .slow { SlowWords(waitsOn) }
                }
            }
            .alignmentGuide(VerticalAlignment.center) { _ in BrandGlyph.side / 2 }
            .opacity(showing == .quiet ? 0 : 1)
            .animation(standing == nil ? KitMotion.leave(Look.Timing.fade) : nil, value: showing == .quiet)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(showing == .slow ? "\(starting), \(waitsOn)" : starting)
            .accessibilityIdentifier(identifier)
            .waits(identifier, standing: standing, stage: $stage, waitsOn: waitsOn, shown: shown)
            .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(KitMotion.leave(Look.Timing.fade))))
        }
    }
}
