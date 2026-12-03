import AppKit

/// How many times each kind of view of the app's was laid out, told by every `layout()` of ours. A
/// change of look between looks already shown changes colours and no size, so of itself it adds
/// none; AppKit lays every view of a window out once at a change of the appearance, so there a
/// kind is laid out as often as it has views, and a pass more is an invalidation of ours. What the
/// tests and the drive hold it to, by count and so whatever the machine.
@MainActor
package enum LayoutPasses {
    /// The passes so far, by the kind of view laid out.
    package private(set) static var ran: [ObjectIdentifier: (kind: NSView.Type, passes: Int)] = [:]

    /// The passes of each view, counted only while a ``RecolourWatch`` watches: it holds its
    /// views, so none made since is mistaken for one of them.
    fileprivate static var byView: [ObjectIdentifier: Int]?

    package static func ran(in view: NSView) {
        let kind = type(of: view)
        ran[ObjectIdentifier(kind), default: (kind, 0)].passes += 1
        byView?[ObjectIdentifier(view), default: 0] += 1
    }

    /// The kinds laid out since `before`, most first, as a person reads them: "SaidText 4,
    /// Banner 2"; nil when there were none.
    package static func said(since before: [ObjectIdentifier: (kind: NSView.Type, passes: Int)]) -> String? {
        let added = ran.compactMap { id, now -> (String, Int)? in
            let passes = now.passes - (before[id]?.passes ?? 0)
            return passes > 0 ? ("\(now.kind)", passes) : nil
        }
        guard !added.isEmpty else { return nil }
        return added.sorted { ($1.1, $0.0) < ($0.1, $1.0) }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }
}

/// What a change of look does to no window, watched from when it is made until ``stop()``: an
/// edit of any text's storage, which is a text measured again, a view of any kind made again or
/// moved, and a view of ours laid out by an invalidation of ours, none of which a recolour needs.
@MainActor
package final class RecolourWatch {
    /// The edits of any text's storage since it was made.
    package private(set) var edits = 0
    private let roots: [NSView]
    /// The views there when it was made, held so that none made since takes the place of one.
    private let held: [NSView]
    private let views: Set<ObjectIdentifier>
    private let frames: [NSRect]
    private var passes: [ObjectIdentifier: Int] = [:]
    private var watch: (any NSObjectProtocol)?

    /// `root` and every view under it.
    package static func views(under root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(views)
    }

    package init(over roots: [NSView]) {
        self.roots = roots
        held = roots.flatMap(Self.views)
        views = Set(held.map { ObjectIdentifier($0) })
        frames = held.map(\.frame)
        LayoutPasses.byView = [:]
        watch = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.edits += 1 }
        }
    }

    /// The views under its roots now that were not there when it was made.
    package var made: [NSView] {
        roots.flatMap(Self.views).filter { !views.contains(ObjectIdentifier($0)) }
    }

    /// The views there when it was made, of any kind, that stand elsewhere now.
    package var moved: [NSView] {
        zip(held, frames).filter { $0.0.frame != $0.1 }.map(\.0)
    }

    /// The views there when it was made laid out more than `times` since: AppKit lays every view
    /// of a window out once at a change of the appearance, so over `times` changes a pass more is
    /// an invalidation of ours.
    package func laidOut(over times: Int) -> [NSView] {
        let passes = LayoutPasses.byView ?? passes
        return held.filter { passes[ObjectIdentifier($0), default: 0] > times }
    }

    /// `views` as a person reads them: each its kind, its identifier and what it is in.
    package static func named(_ views: [NSView]) -> String {
        views.map { "\(type(of: $0))\($0.identifier.map { " \($0.rawValue)" } ?? "")\($0.superview.map { " in \(type(of: $0))" } ?? "")" }.joined(separator: ", ")
    }

    package func stop() {
        guard let watch else { return }
        NotificationCenter.default.removeObserver(watch)
        self.watch = nil
        passes = LayoutPasses.byView ?? [:]
        LayoutPasses.byView = nil
    }
}
