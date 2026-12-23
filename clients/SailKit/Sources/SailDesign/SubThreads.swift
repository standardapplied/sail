import Foundation
import SailAPI

/// The words said of a thread's sub-threads, each once: the threads an agent started from it to hand off a piece of its work.
public enum SubThreadWords {
    /// A row's chevron, to VoiceOver: its sub-threads shown under it, or put away.
    public static let show = "Show sub-threads", hide = "Hide sub-threads"
    /// What a row of the block in the conversation offers: the sub-thread opened; its agent's open turn stopped and the sub-thread
    /// opened for its owner to write in.
    public static let inspect = "Inspect", takeOver = "Take over"
    /// A sub-thread's header, before its title, where the thread it was started from is not held to name.
    public static let parent = "Parent thread"
    /// A thread's sub-threads that could not be read, under its row.
    public static let cannotList = "Sail can’t list its sub-threads"
    /// Under a thread's sub-threads while more are left to read.
    public static let showMore = "Show more"

    /// How many sub-threads a thread has, said with its row to VoiceOver: "2 sub-threads".
    public static func count(_ count: Int) -> String {
        "\(count) \(count == 1 ? "sub-thread" : "sub-threads")"
    }

    /// The head of the block in the conversation: how many sub-threads it lists and how many of them have an agent's turn open,
    /// which goes unsaid at none: "2 sub-threads · 1 running".
    public static func head(_ count: Int, running: Int) -> String {
        running > 0 ? "\(Self.count(count)) · \(running) running" : Self.count(count)
    }

    /// A sub-thread whose agent's turn has been open for `seconds`: "Working · 6 min".
    public static func working(for seconds: Double) -> String {
        "Working · \(Ago.span(seconds))"
    }

    /// The phone's head of the block, where its glyphs say the rest: "2 sub-threads · 1 working", the working unsaid at none.
    public static func compactHead(_ count: Int, working: Int) -> String {
        working > 0 ? "\(Self.count(count)) · \(working) working" : Self.count(count)
    }
}

/// The block in a thread's conversation where its agent started sub-threads (DESIGN-SYSTEM.md section 5, Sub-threads): its head,
/// how many it lists and how many are running, and a row a sub-thread.
public struct SpawnFacts: Equatable, Sendable {
    /// A sub-thread's row: its state's glyph, none at rest; its title; its agent's mark, where the app has one for it; what it is
    /// doing, in a few words, none at rest; how long its agent's turn has been open, while one is ("6 min"); and whether Inspect
    /// and Take over are offered. One not read yet (`pending`) says its title and its agent as the note of its start did, and
    /// offers nothing.
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let status: Status?
        public let agent: ProgramMark?
        public let said: String
        public let pending: Bool
        public let takesOver: Bool
        public let span: String?

        public init(
            id: String, title: String, status: Status? = nil, agent: ProgramMark? = nil, said: String = "", pending: Bool = false, takesOver: Bool = false,
            span: String? = nil
        ) {
            self.span = span
            self.id = id
            self.title = title
            self.status = status
            self.agent = agent
            self.said = said
            self.pending = pending
            self.takesOver = takesOver
        }

        /// Its words for VoiceOver: its title, its agent's name and what it is doing.
        public var voiced: String {
            [title, agent?.said, said.isEmpty ? status?.said : said].compactMap(\.self).joined(separator: ", ")
        }

        /// What the phone's row says at its end, where its glyph says the state: how long its agent has worked while it works,
        /// else what it is doing ("Done", "Needs you").
        public var short: String {
            span ?? said
        }
    }

    public let rows: [Row]
    /// How many of its rows' agents have a turn open.
    public let running: Int

    public init(rows: [Row], running: Int) {
        self.rows = rows
        self.running = running
    }

    public var head: String {
        SubThreadWords.head(rows.count, running: running)
    }
}

/// The block's measures: a card at the well's corner under a hairline edge; its head and each row 36 tall, a hairline between
/// them; its words a card's padding in from its edge; the glyph's column and a row's gap before the title, as a list row's; a
/// group's gap between what stands at a row's end; its buttons a cluster's gap apart, the last ending a cluster's gap inside
/// the edge, so its words stand a card's padding in.
public enum SpawnMeasure {
    public static let row = 36.0, padding = Look.Space.m, radius = Look.Corner.box
    public static let glyph = StatusGlyph.side, glyphGap = Look.Space.s, gap = Look.Space.m
    public static let buttonGap = Look.Space.xs, buttonEnd = Look.Space.xs

    /// How tall the block is with `rows` rows: its head, the rows, and the hairlines between them.
    public static func height(rows: Int) -> Double {
        Double(rows + 1) * row + Double(rows) * Look.hairline
    }
}

extension ProgramMark {
    /// The mark of the agent `id` (a harness's id, `claude-code`); nil for one the app has no mark for.
    public static func of(agent id: String?) -> ProgramMark? {
        guard let id, Member.Harness(rawValue: id) != nil else { return nil }
        return of(harness: id)
    }
}
