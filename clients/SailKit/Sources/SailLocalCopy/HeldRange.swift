/// The messages of a thread the copy holds: `lo` to `hi`, every `seq` between, since a thread's
/// `seq` has no holes. A hole is then two numbers, never a query, and the start of the thread is
/// reached when `lo` is 1.
public struct HeldRange: Equatable, Sendable {
    public let lo: Int
    public let hi: Int

    public init(lo: Int, hi: Int) {
        self.lo = lo
        self.hi = hi
    }

    /// The range `seqs` make, nil when there are none or they are not one after another.
    init?(seqs: [Int]) {
        let sorted = seqs.sorted()
        guard let first = sorted.first, let last = sorted.last, last - first + 1 == sorted.count, Set(sorted).count == sorted.count else {
            return nil
        }
        self.init(lo: first, hi: last)
    }

    public var reachedStart: Bool {
        lo == 1
    }

    /// Whether every `seq` of `other` is in this range.
    func covers(_ other: HeldRange) -> Bool {
        lo <= other.lo && hi >= other.hi
    }

    /// What a page of messages does to what is held.
    enum Merge: Equatable, Sendable {
        /// The page touches the range or lies in it: the range grows to take it.
        case extended(HeldRange)
        /// The page is newer and leaves a hole: the older range goes, so what is held stays one
        /// range and has no hole.
        case replaced(HeldRange)
        /// The page is older and leaves a hole: it is not kept.
        case ignored
    }

    /// What `page` does to `held`, the range held now, if any.
    static func merge(_ page: HeldRange, into held: HeldRange?) -> Merge {
        guard let held else { return .replaced(page) }
        if page.lo <= held.hi + 1, page.hi >= held.lo - 1 {
            return .extended(HeldRange(lo: min(page.lo, held.lo), hi: max(page.hi, held.hi)))
        }
        return page.hi > held.hi ? .replaced(page) : .ignored
    }
}
