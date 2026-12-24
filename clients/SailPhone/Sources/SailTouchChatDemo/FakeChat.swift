import Foundation
import SailAPI
import SailChat
import SailDesign
import SailSession
import SailTouchChat

/// A thread made up by hand for the gallery and for tests: every block a message can hold, an ask, sub-threads, a queued agent and
/// a message still streaming. Names and words are invented and say so.
public enum FakeChat {
    public static let thread = "t-renewals"
    public static let me = "p-maya"

    /// The members the `@` list offers.
    public static let members = [
        MentionCandidate(id: "p-jon", name: "Jon Ellis"),
        MentionCandidate(id: "p-ada", name: "Ada Lindqvist"),
        MentionCandidate(id: "p-ravi", name: "Ravi Menon"),
        MentionCandidate(id: "a-cos", name: "Chief of Staff", agent: true),
        MentionCandidate(id: "a-claude", name: "Claude Code", agent: true),
        MentionCandidate(id: "a-codex", name: "Codex", agent: true),
    ]

    public static let names = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.name) })

    static let showcase = """
    # Renewals, week 51

    Three renewals fall due in **January**. Two are *in hand*; ~~the third~~ needs `<@p-jon>`. See the [renewal sheet](https://example.com/renewals) for terms.

    ## What I did

    - Drafted the nudge to Northwind
      - kept it short, one ask
      - copied `<@a-claude>` for the contract text
    - Checked the **renewal dates** against the ledger
    - Booked a review for Friday

    1. Send the terms
    2. Wait for the reply
    3. Close the loop

    > Northwind's contract ends on 31 January. Nobody has replied to their note from 9 December.

    ```swift
    struct Renewal: Identifiable {
        let id: String
        var due: Date
        func daysLeft(from today: Date) -> Int { Calendar.current.dateComponents([.day], from: today, to: due).day ?? 0 }
    }
    ```

    | Customer | Due | Owner |
    | :-- | :-: | --: |
    | Northwind | 31 Jan | Jon |
    | Harbor Works | 14 Jan | Ada |
    | Lanternfly | 2 Feb | Ravi |

    ---

    That is all for now.
    """

    static let streaming = """
    ## Plan

    I am running the terminal suites now, then I will write up what failed.

    1. Build the package
    2. Run the **terminal** suites
    3. Collect the failures in `report.md`

    ```sh
    swift test --filter TerminalTests
    ```

    The first run passed 214 tests and skipped 3. Looking at the skips next, because they all touch the same fixture and I would like to know why before I say anything about the rest of the suite, which looks healthy so far.
    """

    /// The thread as lines, oldest first.
    public static func lines(streamed: Int? = nil) -> [ThreadLine] {
        var lines: [ThreadLine] = []
        let today = Calendar.current.startOfDay(for: .now)
        func add(_ id: String, _ facts: MessageFacts, comment: Bool = false, day: Date? = nil) {
            lines.append(ThreadLine(key: .message(id), facts: .message(facts), comment: comment, names: names, day: day))
        }
        add("m0", .line("Woke on schedule, weekdays 08:30"), day: Calendar.current.date(byAdding: .day, value: -1, to: today))
        add("m1", .said(by: .init("Chief of Staff", agent: true), at: "8:31", text: "Three renewals fall due in January. Two are in hand. Northwind has gone quiet, so I’d like to nudge the owner in their thread.", grouped: false))
        lines.append(ThreadLine(key: .message("ask1"), facts: .ask(AskFacts(
            about: "Chief of Staff wants to post in another thread",
            body: .words("Northwind’s contract ends on 31 January and nobody has replied to their note from 9 December. @Jon could you send the renewal terms this week?"),
            buttons: [
                CardButton(title: "Approve and send", kind: .inkPrimary, decision: .allow, trailing: false),
                CardButton(title: "Edit first", kind: .secondary, decision: .allowAlways, trailing: false),
                CardButton(title: "Deny", kind: .secondary, decision: .deny, trailing: false),
            ],
            state: .open
        ))))
        add("m2", .mine(by: "Maya Okafor", at: "9:12", text: "<@a-claude> add Split right, Split down and Close to the terminal header. Then ask <@p-jon> to look at it.", sending: .sent, grouped: false), day: today)
        add("m3", .said(by: .init("Claude Code", agent: true), at: "9:14", text: showcase, grouped: false))
        add("m4", .said(by: .init("Claude Code", agent: true), at: "9:15", text: "The header has the three icons now. I split the proof and the spec into two sub-threads.", grouped: true))
        add("m5", .steps(.init(count: 3, worked: 140, open: true, lines: [
            .init("Edited", target: "TerminalHeader.swift", meta: "+42 −7"),
            .init("Ran", target: "swift test", meta: "214 passed"),
            .init("Read", target: "DESIGN.md", meta: "failed", failed: true),
        ])))
        add("m5b", .steps(.init(count: 14, worked: 360)))
        lines.append(ThreadLine(key: .spawned("s1"), facts: .spawned(SpawnFacts(rows: [
            .init(id: "c1", title: "Drive steps", status: Status(.working, said: "Working"), agent: ProgramMark(.claudeCode, said: "Claude Code"), said: "Working · 6 min", takesOver: true),
            .init(id: "c2", title: "Update the design spec", status: Status(.done, said: "Done"), agent: ProgramMark(.codex, said: "Codex"), said: "Done"),
        ], running: 1))))
        add("m6", .said(by: .init("Ravi Menon"), at: "9:20", text: "Looks right. Can you also send it to <@p-ada>?", grouped: false), comment: true)
        add("m7", .mine(by: "Maya Okafor", at: "9:21", text: "Sending the terms now.", sending: .pending, grouped: false))
        add("m8", .mine(by: "Maya Okafor", at: "9:21", text: "The server did not take this one.", sending: .failed("Sail couldn’t reach the server."), grouped: true))
        lines.append(ThreadLine(key: .new, facts: .message(.new)))
        add("m9", .said(by: .init("Chief of Staff", agent: true), at: "9:30", text: "Done. Northwind has the terms.", grouped: false))
        if let streamed {
            lines.append(ThreadLine(key: .speaking, facts: .message(.speaking(by: "Claude Code", text: String(streaming.prefix(streamed)), grouped: false)), names: names))
        }
        return lines
    }

    /// The line under the conversation: the agent working, and the queued one after it.
    public static let activity = ActivityLine(mark: .working, strong: "Claude Code", trail: " is working · Codex is next")

    /// `count` short lines of every kind, for measuring a long thread: the same facts, a different id each.
    public static func long(_ count: Int) -> [ThreadLine] {
        (0 ..< count).map { index in
            let key = ThreadLine.Key.message("long\(index)")
            switch index % 5 {
            case 0: return ThreadLine(key: key, facts: .message(.said(by: .init("Claude Code", agent: true), at: "9:\(10 + index % 50)", text: "Line \(index): the header has the **three** icons now, and `swift test` passes.\n\n- one\n- two", grouped: false)), names: names)
            case 1: return ThreadLine(key: key, facts: .message(.mine(by: "Maya Okafor", at: "9:\(10 + index % 50)", text: "Line \(index): looks right, thanks <@p-jon>.", sending: .sent, grouped: false)), names: names)
            case 2: return ThreadLine(key: key, facts: .message(.said(by: .init("Ravi Menon"), at: "9:\(10 + index % 50)", text: "Line \(index): a long one so it wraps over two lines at least, and then some more words after it to be sure of that.", grouped: false)), names: names)
            case 3: return ThreadLine(key: key, facts: .message(.line("Line \(index): Woke on schedule")))
            default: return ThreadLine(key: key, facts: .message(.said(by: .init("Claude Code", agent: true), at: "9:\(10 + index % 50)", text: "```sh\nswift test --filter Line\(index)\n```", grouped: true)), names: names)
            }
        }
    }
}
