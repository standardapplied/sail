import SailAPI
import SailChat
import SailControls
import SailLook

/// The inbox row: each kind of item, snoozed, put in each pose.
@MainActor
extension GalleryEntry {
    static let inboxRow = GalleryEntry(name: "inbox-row", title: "Inbox row", columns: 2, specimens: inboxRows)

    static func inboxRows(look: Look, mono: LabelFont) -> [Specimen] {
        let permission = CardButton.offered(.permission, always: false)
        func item(_ kind: InboxKind, _ text: String, channel: String = "app", ago: String = "4 min ago", snoozed: TwoLineRow.Snoozed? = nil) -> TwoLineRow {
            .inbox(kind, text: text, channel: channel, ago: ago, snoozed: snoozed)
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
            row("rest, an ask", ask, look: look, mono: mono, actions: actions(.ask, permission)),
            row("hover", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(hovered: true)),
            row("chosen", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(chosen: true)),
            row("chosen, the keys", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(chosen: true, keys: true)),
            row("approval", item(.approval, "Claude, for Grace, wants to deploy to production", ago: "12 min ago"), look: look, mono: mono, actions: actions(.approval, permission)),
            row("limit", item(.limit, "Claude reached the $10 limit of Nightly report", channel: "finance", ago: "1 h ago"), look: look, mono: mono, actions: actions(.limit), pose: Pose(hovered: true)),
            row("review", item(.review, "Grace asked you to review the onboarding checklist", ago: "2 h ago"), look: look, mono: mono, actions: actions(.review)),
            row("waits", item(.waits, "Waits on you: Rename the staging bucket", channel: "infra", ago: "3 h ago"), look: look, mono: mono, actions: actions(.waits)),
            row("mention", item(.mention, "Grace: @Ada can you look at the numbers?", channel: "acme", ago: "1 d ago"), look: look, mono: mono, actions: actions(.mention)),
            row("snoozed until the next reply", item(.mention, "Grace: @Ada can you look at the numbers?", channel: "acme", ago: "1 d ago", snoozed: .nextReply), look: look, mono: mono, actions: actions(.mention)),
            row("snoozed until a time", item(.review, "Grace asked you to review the onboarding checklist", ago: "2 h ago", snoozed: .until("tomorrow at 9:00")), look: look, mono: mono, actions: actions(.review)),
            row("narrow, hover", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(width: narrow, hovered: true)),
            row("overflow", long, look: look, mono: mono, actions: actions(.approval, permission)),
            row("overflow, hover", long, look: look, mono: mono, actions: actions(.approval, permission), pose: Pose(hovered: true)),
            row("right to left", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(rightToLeft: true)),
            row("right to left, hover", ask, look: look, mono: mono, actions: actions(.ask, permission), pose: Pose(hovered: true, rightToLeft: true)),
        ]
    }
}
