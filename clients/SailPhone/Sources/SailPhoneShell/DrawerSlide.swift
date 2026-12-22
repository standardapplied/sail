import Foundation

/// How the drawer of a compact width answers a finger, in numbers alone: which pans are its, how far a pan has drawn it, and where it
/// comes to rest when the finger lifts. Its progress runs from 0, shut, to 1, open; a distance across is signed toward the side the
/// page goes when the drawer opens.
struct DrawerSlide: Equatable {
    /// How far the page travels between shut and open: the drawer's width.
    let width: Double

    /// How many times further across than down a pan's first movement goes to be the drawer's: about 34 degrees off the horizontal
    /// at most, so a scroll that leans is the scroll's.
    static let steepness = 1.5
    /// How fast, in points a second, a finger lifts moving for its direction alone to decide, however short the pan.
    static let flick = 400.0

    /// The drawer's width in a container `width` wide: its usual width, never more than leaves a sliver of the page in sight.
    static func width(in width: Double) -> Double {
        min(340, width * 0.84)
    }

    /// Whether a touch may become the drawer's at all, with the drawer `progress` out: on a tab's root (`canOpen`), or wherever the
    /// drawer is out. Over a pushed page with the drawer shut it is none of the drawer's, so the edge keeps its one meaning, Back.
    func receives(progress: Double, canOpen: Bool) -> Bool {
        canOpen || progress > 0
    }

    /// Whether a pan whose first movement went `across` and `down` is the drawer's: clearly sideways, toward opening where the drawer
    /// is not all the way open and the page is a tab's root, or toward shutting where it is out at all.
    func owns(across: Double, down: Double, progress: Double, canOpen: Bool) -> Bool {
        guard abs(across) > Self.steepness * abs(down) else { return false }
        return across > 0 ? canOpen && progress < 1 : progress > 0
    }

    /// Where a pan that took hold with the drawer `start` out has it once the finger has gone `across` since: one point of the page
    /// to one of the finger, held between shut and open.
    func progress(from start: Double, across: Double) -> Double {
        min(1, max(0, start + across / width))
    }

    /// The start ``progress(from:across:)`` maps from so a pan taking hold `across` from where it touched down leaves the drawer
    /// where it stands at `progress`: picked up mid-way, it does not jump to the finger.
    func start(at progress: Double, across: Double) -> Double {
        progress - across / width
    }

    /// Whether the drawer comes to rest open, the finger lifting with it `progress` out and moving at `speed` points a second toward
    /// opening: a flick goes its way, else the nearer end.
    func opens(progress: Double, speed: Double) -> Bool {
        abs(speed) >= Self.flick ? speed > 0 : progress >= 0.5
    }
}

/// The drawer coming to rest: a critically damped spring from where it was let go, carrying the finger's speed, as `.smooth` of 0.28
/// seconds moves. It never bounces: where the speed would carry it past its end, it stops at the end.
struct DrawerSettle: Equatable {
    let from: Double
    /// Drawer widths a second, toward opening.
    let speed: Double
    let to: Double

    static let response = 0.28
    /// Close enough to the end to be there: under half a pixel of a 340 point drawer at 3x.
    static let near = 0.0005

    /// Where the drawer stands `elapsed` seconds in, and whether it has come to rest.
    func at(_ elapsed: Double) -> (progress: Double, done: Bool) {
        let omega = 2 * Double.pi / Self.response
        let away = from - to
        let off = (away + (speed + omega * away) * elapsed) * exp(-omega * elapsed)
        let passed = away != 0 && off * away < 0
        let progress = passed ? to : min(1, max(0, to + off))
        return (progress, abs(progress - to) < Self.near)
    }
}
