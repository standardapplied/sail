import SailAPI
import SailChat
import SailControls
import SailLook

/// The inbox row, on one line: each kind of item, its glyph leading, snoozed, put in each pose.
@MainActor
extension GalleryEntry {
    static let inboxRow = GalleryEntry(name: "inbox-row", title: "Inbox row", columns: 2, specimens: inboxRows)

    static func inboxRows(look: Look, mono: LabelFont) -> [Specimen] {
        let permission = CardButton.offered(.permission, always: false)
        func item(_ kind: InboxKind, _ text: String, channel: String = "app", ago: String = "4 min", snoozed: InboxLine.Snoozed? = nil) -> InboxLine {
            InboxLine(kind: kind, text: text, channel: channel, snoozed: snoozed, time: ago)
        }
        func actions(_ kind: InboxKind, _ answers: [CardButton] = []) -> [SailList.Action] {
            let done: @MainActor () -> Void = {}
            return InboxRow.actions(answers: answers, answer: { _ in }, snooze: { _ in }, done: kind.canBeMarkedDone ? done : nil)
        }
        let ask = item(.ask, "Claude, for Ada, wants to run npm run deploy in the docs workspace")
        let long = item(
            .approval, "Codex, for Maximiliana Featherstonehaugh-Okonkwo, wants to merge the billing migration to main and deploy it to every region tonight",
            channel: "billing-and-invoicing-platform-team"
        )
        return [
            inboxLine("rest, an ask", ask, look: look, mono: mono, actions: actions(.ask, permission)),
            inboxLine("hover", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(hovered: true)),
            inboxLine("chosen", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(chosen: true)),
            inboxLine("chosen, the keys", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(chosen: true, keys: true)),
            inboxLine("approval", item(.approval, "Claude, for Grace, wants to deploy to production", ago: "12 min"), look: look, mono: mono, actions: actions(.approval, permission)),
            inboxLine("limit", item(.limit, "Claude reached the $10 limit of Nightly report", channel: "finance", ago: "1 h"), look: look, mono: mono, actions: actions(.limit), pose: Pose(hovered: true)),
            inboxLine("review", item(.review, "Grace asked you to review the onboarding checklist", ago: "2 h"), look: look, mono: mono, actions: actions(.review)),
            inboxLine("waits", item(.waits, "Waits on you: Rename the staging bucket", channel: "infra", ago: "3 h"), look: look, mono: mono, actions: actions(.waits)),
            inboxLine("mention", item(.mention, "Grace: @Ada can you look at the numbers?", channel: "acme", ago: "1 d"), look: look, mono: mono, actions: actions(.mention)),
            inboxLine("snoozed until the next reply", item(.mention, "Grace: @Ada can you look at the numbers?", channel: "acme", ago: "1 d", snoozed: .nextReply), look: look, mono: mono, actions: actions(.mention)),
            inboxLine("snoozed until a time", item(.review, "Grace asked you to review the onboarding checklist", ago: "2 h", snoozed: .until("tomorrow at 9:00")), look: look, mono: mono, actions: actions(.review)),
            inboxLine("narrow, hover", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(width: narrow, hovered: true)),
            inboxLine("overflow", long, look: look, mono: mono, actions: actions(.approval, permission)),
            inboxLine("overflow, hover", long, look: look, mono: mono, actions: actions(.approval, permission), pose: Pose(hovered: true)),
            inboxLine("right to left", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(rightToLeft: true)),
            inboxLine("right to left, hover", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(hovered: true, rightToLeft: true)),
            inboxLine("a kind this Mac does not know: its glyph's place kept", InboxLine(kind: nil, text: "Something new needs you", channel: "app", snoozed: nil, time: "5 min"), look: look, mono: mono, actions: []),
        ]
    }

    /// A list of one inbox row on the surface, put in the pose; its actions over its end.
    static func inboxLine(_ label: String, _ line: InboxLine, look: Look, mono: LabelFont, actions: [SailList.Action], pose: Pose = Pose()) -> Specimen {
        listed(label, SailList.Item(id: "row", name: line.text, voice: line.said, content: InboxRowCell(line, look: look), actions: actions), style: .line, width: wide, look: look, mono: mono, pose: pose)
    }
}
