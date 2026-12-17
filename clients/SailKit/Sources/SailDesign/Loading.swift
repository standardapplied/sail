/// Where a wait stands by how long it has waited (DESIGN-SYSTEM.md section 3.6, Loading): nothing at all for
/// ``Look/Timing/skeletonDelay``, so a fast answer flashes nothing; then the region's skeleton, or a control's spinner; and
/// from ``Look/Timing/slowSaid`` one line under it saying what it waits on.
public enum LoadingStage: Equatable, Sendable, CaseIterable {
    case quiet, skeleton, slow
}

/// The loading rules every wait follows, one decision each: which stage a wait shows, when it next changes, how its content
/// arrives, and whether its pulse runs.
public enum Loading {
    /// The stage a wait shows `waited` seconds after it began.
    public static func stage(waited: Double) -> LoadingStage {
        waited < Look.Timing.skeletonDelay ? .quiet : waited < Look.Timing.slowSaid ? .skeleton : .slow
    }

    /// How many seconds after `waited` the stage changes next, nil once it says it is slow.
    public static func next(waited: Double) -> Double? {
        switch stage(waited: waited) {
        case .quiet: Look.Timing.skeletonDelay - waited
        case .skeleton: Look.Timing.slowSaid - waited
        case .slow: nil
        }
    }

    /// How content takes the loader's place: over this many seconds, the skeleton fading out as it fades in, where the loader
    /// showed; nil, at once, where it never did (a fast answer shows no fade either). No least time for a skeleton shown.
    public static func arrival(loaderShown: Bool) -> Double? {
        loaderShown ? Look.Timing.fade : nil
    }

    /// Whether a skeleton pulses: only shown, in a window seen, and with motion not reduced; it stands still at full strength
    /// otherwise.
    public static func pulses(shown: Bool, reduced: Bool) -> Bool {
        shown && !reduced
    }

    /// How strong row `row` of a pulsing skeleton stands `elapsed` seconds after it showed: full until its row's
    /// ``SkeletonMeasure/delay(_:)``, then down to ``SkeletonMeasure/low`` and back each ``Look/Timing/pulse`` on the breathe
    /// curve (``Look/Ease/breathe``).
    public static func pulse(elapsed: Double, row: Int) -> Double {
        let since = elapsed - SkeletonMeasure.delay(row)
        guard since > 0 else { return 1 }
        let phase = since.truncatingRemainder(dividingBy: Look.Timing.pulse) / Look.Timing.pulse
        let half = phase < 0.5 ? phase * 2 : (1 - phase) * 2
        return 1 - (1 - SkeletonMeasure.low) * eased(half, Look.Ease.breathe)
    }

    /// A cubic Bézier timing curve's progress at `x` in 0...1, the CSS `cubic-bezier`'s, solved for its x by bisection.
    public static func eased(_ x: Double, _ curve: (x1: Double, y1: Double, x2: Double, y2: Double)) -> Double {
        let at = { (t: Double, one: Double, two: Double) in 3 * (1 - t) * (1 - t) * t * one + 3 * (1 - t) * t * t * two + t * t * t }
        var low = 0.0, high = 1.0
        for _ in 0 ..< 32 {
            let mid = (low + high) / 2
            if at(mid, curve.x1, curve.x2) < x { low = mid } else { high = mid }
        }
        return at((low + high) / 2, curve.y1, curve.y2)
    }
}

/// One wait as a loader follows it on a clock of seconds: when it began, and when its content came, which ends it whatever stage
/// it stood at.
public struct LoadingWait: Equatable, Sendable {
    public let began: Double
    public private(set) var ended: Double?

    public init(began: Double) {
        self.began = began
    }

    /// Its content came at `now`; a second arrival changes nothing.
    public mutating func end(at now: Double) {
        if ended == nil { ended = max(began, now) }
    }

    /// What it shows at `now`: its stage while it waits, nil once its content came.
    public func stage(at now: Double) -> LoadingStage? {
        if let ended, now >= ended { return nil }
        return Loading.stage(waited: now - began)
    }

    /// Whether its loader ever showed: it waited past ``Look/Timing/skeletonDelay``, as far as `now` where it still waits.
    public func shown(by now: Double) -> Bool {
        Loading.stage(waited: min(ended ?? now, now) - began) != .quiet
    }

    /// How its content takes the loader's place (``Loading/arrival(loaderShown:)``), once it came.
    public var arrival: Double? {
        ended.flatMap { Loading.arrival(loaderShown: shown(by: $0)) }
    }
}

/// A row of a skeleton, the shape of the row it stands for, so it stands on the same grid as the rows that take its place.
public enum SkeletonRow: Equatable, Sendable {
    /// A side panel's one-line row (``ListRowMeasure``) at `level`, its glyph column a disc or kept empty.
    case list(level: Int, glyph: Bool)
    /// A side panel's two-line row: a disc, a title bar over a shorter detail bar.
    case twoLine
    /// A side panel's sub-head (``SectionMeasure``): one bar at the content inset, no glyph.
    case subHead
    /// A page's list row in the main surface (``RowStyle/list``, two lines): an icon's square where `glyph`, a title bar over a
    /// detail bar, and a short bar at its end where its word or its button stands.
    case page(glyph: Bool)
    /// A conversation's message (``MessageRowMeasure``): the author's disc, the name's bar and `lines` lines of words.
    case message(lines: Int)
}

/// One shape of a skeleton row: a bar, an icon's square, or a disc, by its leading edge and top inside its row, and its width
/// as points or as a part of the room left after its leading edge (`fraction`).
public struct SkeletonBar: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
        case bar, square, disc
    }

    public let shape: Shape
    public let x: Double, y: Double
    public let width: Double, fraction: Bool
    public let height: Double
    /// It stands at the row's trailing end, `x` in from it.
    public let trailing: Bool
    /// How far from the row's trailing end it stops at most, as the row's words stop.
    public let end: Double

    public init(_ shape: Shape, x: Double, y: Double, width: Double, fraction: Bool = false, height: Double, trailing: Bool = false, end: Double = 0) {
        self.shape = shape
        self.x = x
        self.y = y
        self.width = width
        self.fraction = fraction
        self.height = height
        self.trailing = trailing
        self.end = end
    }

    /// Its corner: a bar's and a square's the mark's, a disc's half its side.
    public var radius: Double {
        shape == .disc ? height / 2 : SkeletonMeasure.radius
    }

    /// Its width in a row `room` wide: its points, never past the room after its edge, or its part of that room.
    public func width(in room: Double) -> Double {
        let left = max(0, room - x - end)
        return fraction ? (left * width).rounded() : min(width, left)
    }
}

/// A skeleton's measures (DESIGN-SYSTEM.md section 3.6, Loading): bars 10 tall at the mark's corner, a glyph's disc, the pulse
/// down to ``Look/dim`` and back each ``Look/Timing/pulse``, each row ``Look/Timing/stagger`` after the one above, at most
/// ``most`` rows whatever the room. Each row's shapes come from the measures of the row it stands for.
public enum SkeletonMeasure {
    public static let bar = 10.0, detail = 8.0, radius = Look.Corner.mark, disc = 14.0, square = 16.0, most = 5
    /// How faint a pulse goes.
    public static let low = Look.dim
    /// How far from a side panel row's trailing end a bar stops at most: where its words stop.
    public static let endInset = ListRowMeasure.tileInset + ListRowMeasure.contentInset
    /// A title bar's width row after row, so rows read as titles of different lengths: points in a side panel, parts of the room
    /// in a page or a message.
    public static let titles = [118.0, 92, 136, 104, 80], parts = [0.62, 0.8, 0.48, 0.7, 0.56]
    /// A message's lines of words but its last, as parts of its column, line after line.
    public static let wordLines = [0.92, 0.86]
    /// A sub-head's bar, a two-line row's detail as a part of its room, a page row's trailing bar, a message's name.
    public static let subHead = 150.0, twoLineDetail = 0.85, pageEnd = 48.0, authors = [80.0, 96]

    /// At most ``most`` of `rows`.
    public static func rows(_ rows: [SkeletonRow]) -> [SkeletonRow] {
        Array(rows.prefix(most))
    }

    /// How long after the first row row `index` begins its pulse.
    public static func delay(_ index: Int) -> Double {
        Double(index) * Look.Timing.stagger
    }

    /// How tall `row` stands: the row it stands for.
    public static func height(_ row: SkeletonRow) -> Double {
        switch row {
        case .list, .subHead: ListRowMeasure.oneLine
        case .twoLine: ListRowMeasure.twoLine
        case .page: RowStyle.list.height
        case let .message(lines): MessageRowMeasure.author.lineHeight + MessageRowMeasure.under + Double(max(1, lines)) * MessageRowMeasure.words.lineHeight
        }
    }

    /// How far apart rows stand: a message's gap between messages, a page's hairline between its rows, no gap between a side
    /// panel's rows.
    public static func gap(_ row: SkeletonRow) -> Double {
        switch row {
        case .message: ConversationMeasure.gap
        case .page: Look.hairline
        case .list, .twoLine, .subHead: 0
        }
    }

    /// The room the line a slow wait adds takes under its skeleton: a small line and its padding.
    public static let slowLine = TextStyle<TextFace.Sans>.small.lineHeight + 2 * Look.Space.xs

    /// The height of `rows` stacked, their gaps between them.
    public static func height(of rows: [SkeletonRow]) -> Double {
        let shown = self.rows(rows)
        return shown.map(height).reduce(0, +) + zip(shown.dropFirst(), shown).map { gap($0.0) }.reduce(0, +)
    }

    /// The shapes of `row`, the `index`th of its skeleton, each where the real row draws what it stands for.
    public static func bars(_ row: SkeletonRow, index: Int) -> [SkeletonBar] {
        let title = titles[index % titles.count], part = parts[index % parts.count]
        let centred = { (side: Double, line: Double) in (line - side) / 2 }
        switch row {
        case let .list(level, glyph):
            let start = ListRowMeasure.tileInset + ListRowMeasure.contentInset + Double(min(level, ListRowMeasure.levels)) * ListRowMeasure.level
            let words = start + ListRowMeasure.glyph + ListRowMeasure.glyphGap
            let disc = SkeletonBar(.disc, x: start + centred(disc, ListRowMeasure.glyph), y: centred(disc, ListRowMeasure.oneLine), width: disc, height: disc)
            return (glyph ? [disc] : []) + [SkeletonBar(.bar, x: words, y: centred(bar, ListRowMeasure.oneLine), width: title, height: bar, end: endInset)]
        case .twoLine:
            let start = ListRowMeasure.tileInset + ListRowMeasure.contentInset, words = start + ListRowMeasure.glyph + ListRowMeasure.glyphGap
            let top = ListRowMeasure.twoLineTop, line = TextStyle<TextFace.Sans>.label.lineHeight, under = TextStyle<TextFace.Sans>.small.lineHeight
            return [
                SkeletonBar(.disc, x: start + centred(disc, ListRowMeasure.glyph), y: top + ListRowMeasure.twoLineTop / 2 + centred(disc, ListRowMeasure.glyph), width: disc, height: disc),
                SkeletonBar(.bar, x: words, y: top + centred(bar, line), width: part, fraction: true, height: bar, end: endInset),
                SkeletonBar(.bar, x: words, y: top + line + centred(detail, under), width: twoLineDetail, fraction: true, height: detail, end: endInset),
            ]
        case .subHead:
            let start = ListRowMeasure.tileInset + ListRowMeasure.contentInset
            return [SkeletonBar(.bar, x: start, y: centred(bar, ListRowMeasure.oneLine), width: subHead, height: bar, end: endInset)]
        case let .page(glyph):
            // With its icon, a page's own row (PageRowFrame): its words centred, its end at the list's trailing inset; without, a
            // main list row (PageList): its words a two-line row's top down, its end at the main inset.
            let start = RowStyle.list.leading, words = start + (glyph ? ListRowMeasure.glyph + Look.Space.m : 0)
            let line = TextStyle<TextFace.Sans>.label.lineHeight, under = TextStyle<TextFace.Sans>.small.lineHeight
            let end = glyph ? RowStyle.list.trailing : ListRowMeasure.mainInset, top = glyph ? centred(line + under, RowStyle.list.height) : ListRowMeasure.twoLineTop
            let icon = SkeletonBar(.square, x: start, y: centred(square, RowStyle.list.height), width: square, height: square)
            let room = end + pageEnd + Look.Space.m
            return (glyph ? [icon] : []) + [
                SkeletonBar(.bar, x: words, y: top + centred(bar, line), width: part, fraction: true, height: bar, end: room),
                SkeletonBar(.bar, x: words, y: top + line + centred(detail, under), width: twoLineDetail, fraction: true, height: detail, end: room),
                SkeletonBar(.bar, x: end, y: top + centred(bar, line), width: pageEnd, height: bar, trailing: true),
            ]
        case let .message(lines):
            let side = MessageRowMeasure.avatar, words = side + MessageRowMeasure.avatarGap
            let name = MessageRowMeasure.author.lineHeight, line = MessageRowMeasure.words.lineHeight
            let below = name + MessageRowMeasure.under
            return [
                SkeletonBar(.disc, x: 0, y: 0, width: side, height: side),
                SkeletonBar(.bar, x: words, y: centred(bar, name), width: authors[index % authors.count], height: bar),
            ] + (0 ..< max(1, lines)).map { at in
                let width = at == max(1, lines) - 1 ? parts[(index + at) % parts.count] : wordLines[at % wordLines.count]
                return SkeletonBar(.bar, x: words, y: below + Double(at) * line + centred(bar, line), width: width, fraction: true, height: bar)
            }
        }
    }
}
