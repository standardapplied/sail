import Foundation
import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// What is happening in a thread, as its sheet says it, each section only where it has something: the agent whose turn is open and
/// since when, with Stop for a person who may direct it and the server's refusal of the last stop; the agents queued behind it in
/// the order they run, each with the words it will answer and what the person may do with it; the thread's sub-threads, a page at a
/// time; and its computer, said in plain words.
public struct ActivitySheetFacts: Equatable, Sendable {
    /// The agent whose turn is open.
    public struct Working: Equatable, Sendable {
        public let agent: String
        public let mark: ProgramMark?
        public let since: Date
        /// The person may stop it.
        public let stops: Bool
        /// Why the server refused the last stop, in its words.
        public let refused: String?
        /// A stop is on its way: Stop stands, dimmed, until the server answers.
        public let stopping: Bool

        public init(agent: String, mark: ProgramMark? = nil, since: Date, stops: Bool, refused: String? = nil, stopping: Bool = false) {
            self.agent = agent
            self.mark = mark
            self.since = since
            self.stops = stops
            self.refused = refused
            self.stopping = stopping
        }
    }

    /// An agent queued behind the open turn, by its id: its name, the start of the message it will answer, what the person may do
    /// with it, the one of those under way, whether anything can be pressed now, and what became of the last one that failed.
    public struct Waiting: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let mark: ProgramMark?
        public let words: String
        public let offers: [QueueOffer]
        public let underWay: QueueOffer?
        public let free: Bool
        public let failed: String?

        public init(id: String, name: String, mark: ProgramMark? = nil, words: String, offers: [QueueOffer] = [], underWay: QueueOffer? = nil, free: Bool = true, failed: String? = nil) {
            self.id = id
            self.name = name
            self.mark = mark
            self.words = words
            self.offers = offers
            self.underWay = underWay
            self.free = free
            self.failed = failed
        }

        /// The message it will answer, quoted, or nothing where it has no words.
        public var quoted: String? {
            words.isEmpty ? nil : "“\(words)”"
        }
    }

    /// A sub-thread: its state's glyph, its title, its agent's name, since when its agent's turn has been open while one is, and
    /// otherwise its state in a word; and the name of the newest file it made, its deliverable, where it made one.
    public struct Child: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let glyph: StatusGlyph?
        public let agent: String?
        public let since: Date?
        public let state: String?
        public let deliverable: String?

        public init(id: String, title: String, glyph: StatusGlyph? = nil, agent: String? = nil, since: Date? = nil, state: String? = nil, deliverable: String? = nil) {
            self.id = id
            self.title = title
            self.glyph = glyph
            self.agent = agent
            self.since = since
            self.state = state
            self.deliverable = deliverable
        }

        /// Its line under the title as of `now`: "Claude Code · working for 6 min", "Codex · done · spec.md".
        public func detail(now: Date) -> String {
            let doing = since.map { "working for " + Ago.span(now.timeIntervalSince($0)) } ?? state.map { $0.prefix(1).lowercased() + $0.dropFirst() }
            return [agent, doing, deliverable].compactMap(\.self).joined(separator: " · ")
        }
    }

    /// The thread's computer: what it is and where it stands, in plain words, and how many of its files changed where the server
    /// counted any.
    public struct Computer: Equatable, Sendable {
        public let title: String
        public let state: String
        public let changed: Int?

        public init(title: String, state: String, changed: Int? = nil) {
            self.title = title
            self.state = state
            self.changed = changed
        }

        /// Its line under the title: "Running · 3 files changed", "Stopped".
        public var detail: String {
            [state, changed.map(ActivitySheetWords.changed)].compactMap(\.self).joined(separator: " · ")
        }
    }

    public enum Section: Equatable, Sendable {
        case now, next, children, computer
    }

    public var now: Working?
    public var next: [Waiting]
    public var children: [Child]
    /// More sub-threads are left to read.
    public var moreChildren: Bool
    /// Why the last read of them failed.
    public var childrenFailed: String?
    public var computer: Computer?

    public init(now: Working? = nil, next: [Waiting] = [], children: [Child] = [], moreChildren: Bool = false, childrenFailed: String? = nil, computer: Computer? = nil) {
        self.now = now
        self.next = next
        self.children = children
        self.moreChildren = moreChildren
        self.childrenFailed = childrenFailed
        self.computer = computer
    }

    /// The sections drawn, in order: each only where it has something to say.
    public var sections: [Section] {
        var sections: [Section] = []
        if now != nil { sections.append(.now) }
        if !next.isEmpty { sections.append(.next) }
        if !children.isEmpty || childrenFailed != nil { sections.append(.children) }
        if computer != nil { sections.append(.computer) }
        return sections
    }
}

/// What a person does in the sheet, by closure: stop the open turn, run a queued agent now or take it out of the queue (by its id),
/// open a sub-thread, read the next page of them, or ask again for the ones whose read failed.
public struct ActivitySheetActions {
    public var stop: @MainActor () -> Void = {}
    public var queue: @MainActor (String, QueueOffer) -> Void = { _, _ in }
    public var open: @MainActor (String) -> Void = { _ in }
    public var more: @MainActor () -> Void = {}
    public var retryChildren: @MainActor () -> Void = {}
    /// Opens the thread's computer's page.
    public var computer: @MainActor () -> Void = {}

    public init() {}
}

/// The words of the sheet, each once.
public enum ActivitySheetWords {
    public static let title = "In this thread"
    public static let now = "Now", next = "Next", children = "Sub-threads", computer = "Computer"
    public static let stop = "Stop", stopping = "Stopping", removeFromQueue = "Remove from queue"
    /// The sheet once everything it said has ended while it is up.
    public static let quiet = "Nothing is happening in this thread now."

    /// The open turn's line: "Working · 6 min".
    public static func working(for seconds: Double) -> String {
        SubThreadWords.working(for: seconds)
    }

    /// How many files a computer changed: "1 file changed", "3 files changed".
    public static func changed(_ files: Int) -> String {
        "\(files) \(files == 1 ? "file" : "files") changed"
    }

    /// The more menu of a queued agent, to VoiceOver.
    public static func more(_ agent: String) -> String {
        "More for \(agent)"
    }
}

/// The sheet's measures (the board's): a sheet's padding at its sides; its title, then each section's head a panel's padding
/// under what is over it; rows at least a two-line row tall with a row's gap between their parts; an agent's mark at the avatar's
/// side and a state's glyph a little over a row's.
enum ActivitySheetMeasure {
    static let side = Look.Space.xl, sectionAbove = Look.Space.l, row = Look.Size.rowTwoLine, gap = Look.Space.m
    static let mark = Look.Size.avatar, glyph = StatusGlyph.side + 4
}

/// The sheet over a thread (``ActivitySheetFacts``): pure over its facts; what is pressed leaves by ``ActivitySheetActions``.
public struct ActivitySheetView: View {
    private let facts: ActivitySheetFacts
    private let actions: ActivitySheetActions
    @Environment(\.look) private var look

    public init(_ facts: ActivitySheetFacts, actions: ActivitySheetActions) {
        self.facts = facts
        self.actions = actions
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SheetTitle(ActivitySheetWords.title)
                if facts.sections.isEmpty {
                    Text(ActivitySheetWords.quiet)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .padding(.top, ActivitySheetMeasure.sectionAbove)
                }
                ForEach(facts.sections, id: \.self) { section in
                    switch section {
                    case .now: if let now = facts.now { SheetSectionHead(ActivitySheetWords.now); NowRow(working: now, stop: actions.stop) }
                    case .next:
                        SheetSectionHead(ActivitySheetWords.next)
                        ForEach(facts.next) { waiting in WaitingRow(waiting: waiting) { actions.queue(waiting.id, $0) } }
                    case .children: children
                    case .computer:
                        if let computer = facts.computer {
                            SheetSectionHead(ActivitySheetWords.computer)
                            ComputerRow(computer: computer, open: actions.computer)
                        }
                    }
                }
            }
            .padding(.horizontal, ActivitySheetMeasure.side)
            .padding(.bottom, Look.Space.xxl)
        }
        .background(Color(look.surface))
        .accessibilityIdentifier("thread-activity-sheet")
    }

    @ViewBuilder
    private var children: some View {
        SheetSectionHead(ActivitySheetWords.children)
        ForEach(Array(facts.children.enumerated()), id: \.element.id) { index, child in
            if index > 0 { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) }
            ChildRow(child: child) { actions.open(child.id) }
        }
        if facts.moreChildren, facts.childrenFailed == nil {
            SheetTextButton(words: SubThreadWords.showMore, action: actions.more)
        }
        if let failed = facts.childrenFailed {
            Text(failed)
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .padding(.top, Look.Space.s)
            SheetTextButton(words: Said.tryAgain, action: actions.retryChildren)
        }
    }
}

/// A row of the sheet: what leads it, its title and the line under it, and what stands at its end.
private struct SheetRow<Lead: View, Detail: View, Trail: View>: View {
    let title: String
    @ViewBuilder let lead: () -> Lead
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let trail: () -> Trail
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: ActivitySheetMeasure.gap) {
            lead()
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                detail()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trail()
        }
        .padding(.vertical, Look.Space.xs)
        .frame(minHeight: ActivitySheetMeasure.row)
    }
}

/// The line under a row's title, in the small style and the secondary ink, one line.
private struct Detail: View {
    let words: String
    @Environment(\.look) private var look

    var body: some View {
        Text(words)
            .sailText(.small)
            .foregroundStyle(Color(look.textSecondary))
            .lineLimit(1)
    }
}

/// Words that say a time gone since `since`, drawn again each second by themselves alone: the sheet around them is not.
private struct Elapsed: View {
    let since: Date
    let words: (Double) -> String

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { timeline in
            Detail(words: words(timeline.date.timeIntervalSince(since)))
        }
    }
}

/// An outlined button of the sheet, a control's height inside a 44 pt target: Stop, Run now; busy, with `busyWords`, while what it
/// sent is on its way.
private struct SheetButton: View {
    let words: String
    var busy = false
    var busyWords: String?
    let action: () -> Void
    @Environment(\.look) private var look
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            BusyLabel(words, busy: busy, saying: busyWords)
                .sailText(.small.weighted(.semibold))
                .foregroundStyle(Color(enabled ? look.text : look.textTertiary))
                .tint(Color(look.textSecondary))
                .padding(.horizontal, Look.Space.m)
                .frame(minHeight: Look.Size.controlRegular)
                .overlay(Capsule().stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
                .frame(minHeight: Look.Size.bar)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A quiet text button under a section: Show more, Try again.
private struct SheetTextButton: View {
    let words: String
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            Text(words)
                .sailText(.labelStrong)
                .foregroundStyle(Color(look.text))
                .frame(minHeight: Look.Size.bar)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// An agent's mark: its program's where the app has one, else its name's letters.
private struct SheetMark: View {
    let name: String
    let mark: ProgramMark?

    var body: some View {
        if let mark { AgentMark(mark: mark, side: ActivitySheetMeasure.mark) } else { AgentMark(name: name, side: ActivitySheetMeasure.mark) }
    }
}

private struct NowRow: View {
    let working: ActivitySheetFacts.Working
    let stop: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetRow(title: working.agent) {
                SheetMark(name: working.agent, mark: working.mark)
            } detail: {
                Elapsed(since: working.since, words: ActivitySheetWords.working(for:))
            } trail: {
                if working.stops {
                    SheetButton(words: ActivitySheetWords.stop, busy: working.stopping, busyWords: ActivitySheetWords.stopping, action: stop)
                        .disabled(working.stopping)
                        .accessibilityLabel("Stop \(working.agent)")
                        .accessibilityIdentifier("thread-activity-stop")
                }
            }
            if let refused = working.refused {
                Text(refused)
                    .sailText(.small)
                    .foregroundStyle(Color(look.error))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, ActivitySheetMeasure.mark + ActivitySheetMeasure.gap)
                    .padding(.bottom, Look.Space.s)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct WaitingRow: View {
    let waiting: ActivitySheetFacts.Waiting
    let offer: (QueueOffer) -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetRow(title: waiting.name) {
                SheetMark(name: waiting.name, mark: waiting.mark)
            } detail: {
                if let quoted = waiting.quoted { Detail(words: quoted) }
            } trail: {
                trail
            }
            if let failed = waiting.failed {
                Text(failed)
                    .sailText(.small)
                    .foregroundStyle(Color(look.error))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, ActivitySheetMeasure.mark + ActivitySheetMeasure.gap)
                    .padding(.bottom, Look.Space.s)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread-activity-queued-\(waiting.id)")
    }

    @ViewBuilder
    private var trail: some View {
        if let underWay = waiting.underWay {
            Text(underWay.underWay)
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
        } else {
            if waiting.offers.contains(.runNow) {
                SheetButton(words: QueueOffer.runNow.title) { offer(.runNow) }
                    .disabled(!waiting.free)
                    .accessibilityLabel("Run \(waiting.name) now")
                    .accessibilityIdentifier("thread-activity-run-now")
            }
            if waiting.offers.contains(.remove) {
                Menu {
                    Button(ActivitySheetWords.removeFromQueue, systemImage: "minus.circle", role: .destructive) { offer(.remove) }
                } label: {
                    Image(systemName: "ellipsis")
                        .sailSymbol(.l, weight: .semibold)
                        .foregroundStyle(Color(look.textSecondary))
                        .frame(width: Look.Size.bar, height: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .disabled(!waiting.free)
                .tip(ActivitySheetWords.more(waiting.name))
                .accessibilityIdentifier("thread-activity-queue-more")
            }
        }
    }
}

private struct ChildRow: View {
    let child: ActivitySheetFacts.Child
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: open) {
            SheetRow(title: child.title) {
                Group {
                    if let glyph = child.glyph { StatusGlyphView(glyph: glyph, side: ActivitySheetMeasure.glyph) } else { Color.clear }
                }
                .frame(width: ActivitySheetMeasure.glyph, height: ActivitySheetMeasure.glyph)
            } detail: {
                if child.since != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in Detail(words: child.detail(now: timeline.date)) }
                } else if !child.detail(now: .now).isEmpty {
                    Detail(words: child.detail(now: .now))
                }
            } trail: {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .tip([child.title, child.detail(now: .now)].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint("Opens the sub-thread")
        .accessibilityIdentifier("thread-activity-child")
    }
}

private struct ComputerRow: View {
    let computer: ActivitySheetFacts.Computer
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: open) {
            SheetRow(title: computer.title) {
                Image(systemName: Symbol.computer.rawValue)
                    .sailSymbol(.xl)
                    .symbolInk(.computer, Color(look.textSecondary))
                    .frame(width: ActivitySheetMeasure.mark, height: ActivitySheetMeasure.mark)
            } detail: {
                Detail(words: computer.detail)
            } trail: {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .tip([computer.title, computer.detail].joined(separator: ", "))
        .accessibilityHint("Opens the thread’s computer")
        .accessibilityIdentifier("thread-activity-computer")
    }
}
