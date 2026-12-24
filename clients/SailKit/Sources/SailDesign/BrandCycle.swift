/// The drawing mark's one cycle as numbers, which every client's drawing follows (Mast's `loading-draw`): over
/// ``Look/Timing/draw`` the sigma's end runs to the whole path by `drawn`, holds to `held`, then its start follows it off, its
/// opacity rising from .35 and falling back; the line's opacity flares from .2 to full at `drawn` and back. Each step eases in and
/// out (Core Animation's `easeInEaseOut`). Under Reduce Motion the mark stands still and whole: ``whole``.
public enum BrandCycle {
    /// The sigma's keyframe times, as parts of the cycle, and its values at each.
    public static let sigmaTimes = [0, Look.Timing.drawn, Look.Timing.held, 1]
    public static let strokeEnd = [0.0, 1, 1, 1], strokeStart = [0.0, 0, 0, 1], sigmaOpacity = [0.35, 1, 1, 0.35]
    /// The line's keyframe times and its opacity at each.
    public static let lineTimes = [0, Look.Timing.drawn, 1]
    public static let lineOpacity = [0.2, 1, 0.2]
    /// The curve of every step: `cubic-bezier(0.42, 0, 0.58, 1)`.
    public static let ease = (x1: 0.42, y1: 0.0, x2: 0.58, y2: 1.0)

    /// The mark at one point of its cycle: how much of the sigma is drawn, from where to where along its path, and how strong the
    /// sigma and the line stand.
    public struct Frame: Equatable, Sendable {
        public let strokeStart: Double, strokeEnd: Double
        public let sigmaOpacity: Double, lineOpacity: Double

        public init(strokeStart: Double, strokeEnd: Double, sigmaOpacity: Double, lineOpacity: Double) {
            self.strokeStart = strokeStart
            self.strokeEnd = strokeEnd
            self.sigmaOpacity = sigmaOpacity
            self.lineOpacity = lineOpacity
        }
    }

    /// The mark still and whole, the sigma drawn end to end and both at full strength.
    public static let whole = Frame(strokeStart: 0, strokeEnd: 1, sigmaOpacity: 1, lineOpacity: 1)

    /// The mark `fraction` of the way through its cycle; past one, the cycle again.
    public static func frame(at fraction: Double) -> Frame {
        let at = fraction - fraction.rounded(.down)
        return Frame(
            strokeStart: value(strokeStart, sigmaTimes, at), strokeEnd: value(strokeEnd, sigmaTimes, at),
            sigmaOpacity: value(sigmaOpacity, sigmaTimes, at), lineOpacity: value(lineOpacity, lineTimes, at)
        )
    }

    /// The mark `seconds` into its drawing.
    public static func frame(after seconds: Double) -> Frame {
        frame(at: seconds / Look.Timing.draw)
    }

    /// The keyframed `values` at `times` read at `at`, eased between the two keyframes it falls between.
    static func value(_ values: [Double], _ times: [Double], _ at: Double) -> Double {
        guard let next = times.firstIndex(where: { $0 > at }), next > 0 else { return values[values.count - 1] }
        let start = times[next - 1], span = times[next] - start
        let progress = Loading.eased((at - start) / span, ease)
        return values[next - 1] + (values[next] - values[next - 1]) * progress
    }
}
