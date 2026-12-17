/// The keys of a strip of tabs (DESIGN-SYSTEM.md section 5, Tabs): one tab stop for the strip, ← and → moving and choosing at once,
/// mirrored right to left, past disabled tabs and without wrapping.
public enum TabsKeys {
    /// The tab chosen after `chosen` when the arrow `forward` (→, or ← right to left) or back is pressed among `tabs`, each an id and
    /// whether it is enabled; `chosen` itself at either end.
    public static func next(after chosen: String, forward: Bool, rightToLeft: Bool = false, in tabs: [(id: String, enabled: Bool)]) -> String {
        guard let at = tabs.firstIndex(where: { $0.id == chosen }) else { return tabs.first(where: \.enabled)?.id ?? chosen }
        let step = forward != rightToLeft ? 1 : -1
        var index = at + step
        while tabs.indices.contains(index) {
            if tabs[index].enabled { return tabs[index].id }
            index += step
        }
        return chosen
    }

    /// Which of the sibling views' keys (⇧⌘[ and ⇧⌘], which wrap round) reaches the tab at `index` from the one chosen at
    /// `chosen` among `count`: the next where both do (two tabs); none for the chosen tab, or one the keys pass over.
    public static func step(to index: Int, from chosen: Int, of count: Int) -> Step? {
        guard count > 1, index != chosen else { return nil }
        if (chosen + 1) % count == index { return .next }
        return (chosen - 1 + count) % count == index ? .previous : nil
    }

    /// One of the sibling views' keys.
    public enum Step: Equatable, Sendable {
        case previous, next
    }
}

/// A strip of tabs' measures: labels 16 apart, each with an 8 pt hit margin either side, a count 4 after its label, the underline
/// 2 pt at a 1 pt corner; 32 tall in a side panel, the bar's 44 in a header.
public enum TabsMeasure {
    public static let between = Look.Space.l, margin = Look.Space.s, countGap = Look.Space.xs
    public static let underline = 2.0, underlineCorner = Look.Corner.full(underline)
    public static let panel = Look.Size.strip, header = Look.Size.bar
    /// The focus ring's box round a label: 24 tall.
    public static let focus = 24.0
}

/// The segmented control's measures (DESIGN-SYSTEM.md section 5, Segmented): 28 tall, its thumb 2 in, each segment as wide as the
/// widest label and 16.
public enum SegmentedMeasure {
    public static let height = Look.Size.controlSmall, inset = 2.0, around = Look.Space.l
}
