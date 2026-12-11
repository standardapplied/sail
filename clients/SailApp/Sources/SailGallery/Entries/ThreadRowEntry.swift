import Foundation
import SailAPI
import SailControls
import SailLook

/// The thread row: a channel's thread in each state, put in each pose.
@MainActor
extension GalleryEntry {
    static let threadRow = GalleryEntry(name: "thread-row", title: "Thread row", columns: 2, specimens: threadRows)

    static func threadRows(look: Look, mono: LabelFont) -> [Specimen] {
        func thread(_ title: String, author: String, text: String, ago: Double, unread: Bool, _ facts: ThreadState.Facts = .init()) -> TwoLineRow {
            let last = ChannelThread.Last(seq: 4, author: author, text: text, at: now.addingTimeInterval(-ago))
            let thread = ChannelThread(
                id: "t", channelID: "app", title: title, visibility: .known(.channel), owner: me, participants: [me], last: last, lastReadSeq: unread ? 3 : 4,
                computer: .init(kind: .known(.workspace), state: .known(.running)), createdAt: now
            )
            return .thread(thread, author: name(author), state: state(facts), now: now)
        }
        let read = thread("Ship the onboarding checklist and the welcome emails", author: "grace", text: "Pushed the copy changes, ready for a look.", ago: 240, unread: false)
        let unread = thread("Quarterly numbers for Acme", author: "grace", text: "Can you check the revenue line before Friday?", ago: 1_800, unread: true)
        let long = thread(
            "Migrate the billing service off the legacy queue and onto the new event stream without dropping a single invoice",
            author: "maxi", text: "I looked at every consumer of the old queue and there are three we did not know about, one of them in the reporting job.",
            ago: 90_000, unread: true, .init(askTo: "maxi")
        )
        let needsYou = thread("Deploy the docs site", author: "grace", text: "Claude wants to run a command.", ago: 30, unread: true, .init(turn: true, askTo: me, agent: true))
        return [
            row("rest", read, look: look, mono: mono),
            row("hover", read, look: look, mono: mono, pose: Pose(hovered: true)),
            row("chosen, the keys or not", read, look: look, mono: mono, pose: Pose(chosen: true, keys: true)),
            row("unread", unread, look: look, mono: mono),
            row("working", thread("Fix the flaky sign-in test", author: "ada", text: "Look at why it fails one run in ten.", ago: 60, unread: false, .init(turn: true, agent: true)), look: look, mono: mono),
            row("needs you", needsYou, look: look, mono: mono),
            row("needs you, hover", needsYou, look: look, mono: mono, pose: Pose(hovered: true)),
            row("waits on someone", thread("Rename the staging bucket", author: "grace", text: "Waiting on Grace to say yes.", ago: 600, unread: false, .init(needs: "grace", stage: .inProgress)), look: look, mono: mono),
            row("paused", thread("Nightly report", author: "ada", text: "Paused with the channel's agents.", ago: 7_200, unread: false, .init(turn: true, agent: true, agentsPaused: true)), look: look, mono: mono),
            row("not started yet, not confirmed", TwoLineRow(title: "Plan the offsite", time: "", detail: ChannelWords.notConfirmed), look: look, mono: mono),
            row("done", thread("Write the release notes", author: "grace", text: "Merged.", ago: 172_800, unread: false, .init(stage: .done)), look: look, mono: mono),
            row("narrow, hover", unread, look: look, mono: mono, pose: Pose(width: narrow, hovered: true)),
            row("overflow", long, look: look, mono: mono),
            row("overflow, hover", long, look: look, mono: mono, pose: Pose(hovered: true)),
            row("right to left", unread, look: look, mono: mono, pose: Pose(rightToLeft: true)),
            row("right to left, hover", unread, look: look, mono: mono, pose: Pose(hovered: true, rightToLeft: true)),
            row("right to left, needs you, hover", needsYou, look: look, mono: mono, pose: Pose(hovered: true, rightToLeft: true)),
            row("right to left, working", thread("Fix the flaky sign-in test", author: "ada", text: "Look at why it fails one run in ten.", ago: 60, unread: false, .init(turn: true, agent: true)), look: look, mono: mono, pose: Pose(rightToLeft: true)),
        ]
    }
}
