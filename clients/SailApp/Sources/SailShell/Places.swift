import Foundation
import SailControls
import SailDesign
import SailPanels

/// Where the window is: a section and what is chosen in it. It carries no words, so a place said
/// again says the names as they are now (``ShellApp/words(of:)``). Settings is a window of its own, and no place of this one.
package enum WindowPlace: Hashable, Sendable {
    /// A channel by its id, the view its switch shows and, in its threads, the thread open; the
    /// board, the setup and the Environment show no thread.
    case channel(String, part: ChannelPart, thread: String?)
    /// The Inbox and the thread an item of it opened in the main surface; none while no item is open.
    case inbox(InboxThread?)
    /// Tasks: the board across channels, which opens no thread of its own (a card's thread opens in its channel).
    case tasks
    /// Terminals and this Mac's terminal chosen, by its session; none while this Mac has none.
    case terminals(String?)
    /// Terminals with a Cloud session open in its main surface.
    case cloudTerminal(CloudSession)

    /// A channel's place as the switch and the threads hold it: its other views keep
    /// no thread.
    package static func channel(_ id: String, part: ChannelPart, open thread: String?) -> WindowPlace {
        .channel(id, part: part, thread: part == .threads ? thread : nil)
    }
}

/// A Cloud session as Terminals shows it in its main surface: its thread, the thread's channel and the session, by theirs.
package struct CloudSession: Hashable, Sendable {
    package let thread: String
    package let channel: String
    package let session: String

    package init(thread: String, channel: String, session: String) {
        self.thread = thread
        self.channel = channel
        self.session = session
    }

    /// Its row's id in Terminals' side panel (``SailPanels/CloudTerminalsModel/Row/id``).
    package var id: String {
        Self.id(thread: thread, session: session)
    }

    /// The id of session `session` of thread `thread`, whose channel need not be known.
    package static func id(thread: String, session: String) -> String {
        "\(thread)/\(session)"
    }
}

/// The places the window showed, in order, and where Back and Forward stand among them.
///
/// Every place the window settles on is visited, whoever moved it there: a click, a key, a menu, a
/// jump, the app landing after a sign-in; but one the window moved to by itself (the Inbox's next
/// item opening as the one open left) takes the place in force instead (``replace(_:)``), the places
/// after it kept. One equal to the place in force is no visit; any other
/// drops the places after the one in force and is pushed, the oldest going past ``cap``. Going back
/// or forward names the nearest place that way the window can still show (``restorable``), drops
/// the ones on the way it cannot, and leaves it ``pending``: the window is moved there through the
/// paths a click takes, and when it settles there the place in force moves to it with nothing
/// pushed. Settling anywhere else is a visit like any other; settling nowhere new while a question is
/// still open, whose answer may move the window there later, keeps it pending, and the question
/// answered by keeping the place in force ends it (``cancelPending(_:)``). Going never goes again, so
/// it cannot loop. Each window keeps its own: the main window's of its places (``History``), Settings' of its pages.
package struct Visits<Place: Hashable & Sendable>: Equatable, Sendable {
    package static var cap: Int {
        50
    }

    package private(set) var entries: [Place] = []
    /// The place in force, by its index; nil while nothing was visited.
    package private(set) var cursor: Int?
    /// The place being gone to, by its index, until the window settles.
    package private(set) var pending: Int?

    package init() {}

    /// The place in force.
    package var current: Place? {
        cursor.map { entries[$0] }
    }

    /// The window settled on `place`.
    package mutating func visit(_ place: Place) {
        if let pending, entries.indices.contains(pending), entries[pending] == place {
            cursor = pending
            self.pending = nil
            return
        }
        guard place != current else { return }
        pending = nil
        let kept = cursor.map { entries.prefix($0 + 1) } ?? []
        entries = Array((kept + [place]).suffix(Self.cap))
        cursor = entries.count - 1
    }

    /// The window moved to `place` by itself (the Inbox's next item opening as the one open left): it takes the place in force,
    /// as a browser's replaced entry does, so Back returns to where the person last chose to go; with none in force, a visit.
    package mutating func replace(_ place: Place) {
        guard let cursor, pending == nil else { return visit(place) }
        guard place != current else { return }
        if cursor > 0, entries[cursor - 1] == place {
            entries.remove(at: cursor)
            self.cursor = cursor - 1
        } else {
            entries[cursor] = place
        }
    }

    /// The window left the place in force for `place`, and it is a place no longer (a form of Settings, let go as it is left): `place`
    /// takes its place, or, gone back or forward to, stands where it stood with the one left dropped.
    package mutating func leave(for place: Place) {
        guard let left = cursor, let going = pending, entries[going] == place else {
            pending = nil
            return replace(place)
        }
        entries.remove(at: left)
        cursor = going > left ? going - 1 : going
        pending = nil
    }

    /// Whether a place the window can still show lies `step` (−1 back, +1 forward) from the one in
    /// force, other than it; `restorable` says what of a place can be shown now.
    package func can(_ step: Int, _ restorable: (Place) -> Place?) -> Bool {
        guard let cursor else { return false }
        var index = cursor + step
        while entries.indices.contains(index) {
            if let shown = restorable(entries[index]), shown != current { return true }
            index += step
        }
        return false
    }

    /// Goes `step` (−1 back, +1 forward): the nearest place that way the window can still show,
    /// as it can be shown now (a thread gone, its channel), left pending; the places passed that it
    /// cannot show, or that would show the place in force again, are dropped. Nil where there is
    /// none, the history unchanged.
    package mutating func go(_ step: Int, _ restorable: (Place) -> Place?) -> Place? {
        guard can(step, restorable), var cursor else { return nil }
        var index = cursor + step
        while let found = entries.indices.contains(index) ? entries[index] : nil {
            if let shown = restorable(found), shown != current {
                entries[index] = shown
                pending = index
                return shown
            }
            entries.remove(at: index)
            if step < 0 {
                index -= 1
                cursor -= 1
                self.cursor = cursor
            }
        }
        return nil
    }

    /// The place being gone to, at index `going`, is no longer: a guard's question it met was answered by keeping the place in
    /// force. Another going since is left as it is.
    package mutating func cancelPending(_ going: Int?) {
        guard pending == going else { return }
        pending = nil
    }

    /// The places newest first, the one in force left out, each once: what the jump field offers
    /// before anything is typed.
    package func recent(_ most: Int) -> [Place] {
        var seen: Set<Place> = current.map { [$0] } ?? []
        return entries.reversed().filter { seen.insert($0).inserted }.prefix(most).map(\.self)
    }

    /// How recently `place` was visited: 0 for the newest entry, nil for one never visited.
    package func age(of place: Place) -> Int? {
        entries.lastIndex(of: place).map { entries.count - 1 - $0 }
    }

    /// Nothing visited: another person's places are not theirs.
    package mutating func clear() {
        self = Visits()
    }
}

/// The main window's places.
package typealias History = Visits<WindowPlace>

/// A place the jump field offers: its kind, what it is called, where it lies (a thread's channel)
/// and where it goes: a place of the window's, or a page of Settings, in its own.
package struct JumpTarget: Equatable, Sendable {
    package enum Kind: Int, CaseIterable, Comparable, Sendable {
        case channel, thread, terminal, settings

        package static func < (one: Kind, other: Kind) -> Bool {
            one.rawValue < other.rawValue
        }
    }

    package enum Goal: Hashable, Sendable {
        case place(WindowPlace)
        case settings(ConfigurePage)
    }

    package let kind: Kind
    package let title: String
    package let context: String?
    package let goal: Goal

    package init(_ kind: Kind, _ title: String, context: String? = nil, place: WindowPlace) {
        self.kind = kind
        self.title = title
        self.context = context
        goal = .place(place)
    }

    package init(_ page: ConfigurePage) {
        kind = .settings
        title = page.title
        context = nil
        goal = .settings(page)
    }

    /// The place of the window it goes to; nil for a page of Settings.
    package var place: WindowPlace? {
        if case let .place(place) = goal { place } else { nil }
    }
}

/// What the jump field lists for what is typed: the app's own places matched by name, no search of
/// the server (none exists yet).
package enum Jump {
    /// The most of one kind it lists, and the most recent places it offers before anything is typed.
    package static let perKind = 6, recentMost = 8

    /// What is typed, as a name: the spaces round it and a channel's leading "#" left out, so
    /// "# web" finds web.
    package static func typed(_ query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("#") ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) : trimmed
    }

    /// How well `title` matches `query`, best first: the title starts with it, a word of it does, or
    /// it holds it; nil where it does not. Case and diacritics are ignored.
    package static func match(_ title: String, _ query: String) -> Int? {
        let fold = { (words: String) in words.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let title = fold(title), query = fold(Self.typed(query))
        guard !query.isEmpty else { return nil }
        if title.hasPrefix(query) { return 0 }
        let words = title.split { !$0.isLetter && !$0.isNumber }
        if words.contains(where: { $0.hasPrefix(query) }) { return 1 }
        return title.contains(query) ? 2 : nil
    }

    /// `targets` matching `query`, by kind in ``JumpTarget/Kind``'s order, each kind's best first:
    /// how well it matches, then how recently it was visited (`age`), then its title; at most
    /// ``perKind`` a kind, each place once.
    package static func rank(_ targets: [JumpTarget], _ query: String, age: (WindowPlace) -> Int?) -> [JumpTarget] {
        var seen: Set<JumpTarget.Goal> = []
        let scored = targets.compactMap { target in match(target.title, query).map { (target, $0, target.place.flatMap(age) ?? .max) } }
        let ordered = scored.sorted { one, other in
            if one.0.kind != other.0.kind { return one.0.kind < other.0.kind }
            if one.1 != other.1 { return one.1 < other.1 }
            if one.2 != other.2 { return one.2 < other.2 }
            return one.0.title.localizedStandardCompare(other.0.title) == .orderedAscending
        }.map(\.0).filter { seen.insert($0.goal).inserted }
        return JumpTarget.Kind.allCases.flatMap { kind in ordered.filter { $0.kind == kind }.prefix(perKind) }
    }
}
