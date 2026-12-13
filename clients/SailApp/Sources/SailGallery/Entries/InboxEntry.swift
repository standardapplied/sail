import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// The person's inbox: items of each kind open and snoozed, writes under way, refused and not known, a page left; while first
/// read, empty, failed, a later read failed, narrow and right to left; and what a row's menu offers for each item.
@MainActor
extension GalleryEntry {
    static let inbox = GalleryEntry(name: "inbox", title: "Inbox", columns: 1, specimens: inboxes)
    static let inboxMenus = GalleryEntry(name: "inbox-menus", title: "Inbox row menus", columns: 4, specimens: inboxMenuSpecimens)

    /// The inbox's widths: across a channel's two columns beside the sidebar on a wide window, and on the least window; its height.
    static let inboxWide = 944.0, inboxNarrow = 660.0, inboxTall = 520.0

    static func inboxes(look: Look, mono: LabelFont) -> [Specimen] {
        let titleFont = try? TitleFont(directory: Gallery.fonts)
        func inbox(_ label: String, _ shows: InboxShows, width: Double = inboxWide, hovered: String? = nil, rightToLeft: Bool = false) -> Specimen? {
            guard let titleFont else { return nil }
            let view = InboxView(look: look, mono: mono, titleFont: titleFont)
            view.show(shows)
            return Specimen(label: label, view: view, size: NSSize(width: width, height: inboxTall), rightToLeft: rightToLeft) { _ in
                view.layoutSubtreeIfNeeded()
                if rightToLeft {
                    Gallery.direct(view)
                    view.layoutSubtreeIfNeeded()
                }
                shown(view)
                if let hovered { view.list.point(at: hovered) }
            }
        }
        let error = SailError.unreachable("the server")
        return [
            inbox("every kind open, snoozed until the next reply and until a time; one under the pointer", .items(inboxItems, more: false, failed: nil), hovered: "deploy"),
            inbox("writes: a snooze under way, refused, and not known", .items(inboxWrites, more: false, failed: nil)),
            inbox("a page left: no count where the pages read may not hold every row, Show More", .items(Array(inboxItems.prefix(3)), more: true, failed: nil)),
            inbox("first read", .reading),
            inbox("empty", .empty),
            inbox("its read failed", .failed(error)),
            inbox("a later read failed", .items(Array(inboxItems.prefix(3)), more: true, failed: error)),
            inbox("narrow", .items(inboxItems, more: false, failed: nil), width: inboxNarrow),
            inbox("right to left", .items(inboxItems, more: false, failed: nil), rightToLeft: true),
        ].compactMap(\.self)
    }

    /// The skeleton bars in `view` drawn at once, as they show once their delay is over.
    private static func shown(_ view: NSView) {
        for bar in view.subviews {
            if bar is Skeleton { bar.alphaValue = 1 }
            shown(bar)
        }
    }

    /// An item of `kind` saying `text` in `channel`, snoozed until `snoozed` where it is.
    static func inboxItem(
        _ id: String, _ kind: InboxKind, _ text: String, channel: String = "app", ago: String = "4 min ago", snoozed: TwoLineRow.Snoozed? = nil, pending: Bool = false,
        outcome: WriteOutcome? = nil
    ) -> InboxRowFacts {
        let snoozes = Snooze.allCases.filter { $0 != .nextReply || snoozed != .nextReply }
        return InboxRowFacts(
            id: id, row: .inbox(kind, text: text, channel: channel, ago: ago, snoozed: snoozed), snoozed: snoozed != nil, snoozes: snoozes,
            marksDone: kind.canBeMarkedDone, pending: pending, outcome: outcome
        )
    }

    static var inboxItems: [InboxRowFacts] {
        [
            inboxItem("deploy", .approval, "Claude Code, for Ada, wants to run npm run deploy in the docs workspace", ago: "just now"),
            inboxItem("question", .ask, "Which region should the staging bucket move to?", channel: "infra", ago: "4 min ago"),
            inboxItem("waits", .waits, "Waits on you: Rename the staging bucket", channel: "infra", ago: "12 min ago"),
            inboxItem("review", .review, "Ready for your review: Ship the onboarding checklist", ago: "1 h ago"),
            inboxItem("mention", .mention, "Grace: @Ada can you look at the numbers before Friday’s call with Acme?", channel: "acme", ago: "2 h ago"),
            inboxItem("numbers", .mention, "Grace: the Q3 numbers are in the sheet", channel: "finance", ago: "1 d ago", snoozed: .nextReply),
            inboxItem("notes", .review, "Ready for your review: Write the release notes", ago: "2 d ago", snoozed: .until("tomorrow at 9:00")),
        ]
    }

    static var inboxWrites: [InboxRowFacts] {
        [
            inboxItem("question", .ask, "Which region should the staging bucket move to?", channel: "infra", outcome: .refused("This credential is read-only.")),
            inboxItem("review", .review, "Ready for your review: Ship the onboarding checklist", ago: "1 h ago", outcome: .unconfirmed),
            inboxItem("numbers", .mention, "Grace: the Q3 numbers are in the sheet", channel: "finance", ago: "1 d ago", snoozed: .until("16:00"), pending: true),
        ]
    }

    /// Rows under the pointer: one that may be marked done, Mark Done and its ⋯ over its end, and an agent's question, its ⋯ alone;
    /// then for an item open, an approval, a question, one snoozed until the next reply and one until a time, and one under way, the
    /// row over the items its menu offers.
    static func inboxMenuSpecimens(look: Look, mono: LabelFont) -> [Specimen] {
        let titleFont = try? TitleFont(directory: Gallery.fonts)
        func hovered(_ label: String, _ facts: InboxRowFacts) -> Specimen? {
            titleFont.map { titleFont in
                let view = InboxView(look: look, mono: mono, titleFont: titleFont)
                view.show(.items([facts], more: false, failed: nil))
                return Specimen(label: label, view: view, size: NSSize(width: MenuSpecimen.width * 2, height: RowStyle.list.head + RowStyle.list.height)) { _ in
                    view.layoutSubtreeIfNeeded()
                    view.list.point(at: facts.id)
                }
            }
        }
        func menu(_ label: String, _ facts: InboxRowFacts) -> Specimen {
            let list = SailList(rowStyle: .list, look: look, mono: mono)
            list.actionsOver = \.surface
            let done: @MainActor () -> Void = {}
            let actions = facts.pending ? [] : InboxRow.actions(answers: [], snoozes: facts.snoozes, answer: { _ in }, snooze: { _ in }, done: facts.marksDone ? done : nil)
            list.entries = [.item(SailList.Item(id: facts.id, name: facts.row.title, voice: facts.said, content: TwoLineRowCell(facts.row, look: look), actions: actions))]
            list.frame = NSRect(x: 0, y: 0, width: MenuSpecimen.width, height: RowStyle.list.height)
            let view = MenuSpecimen(list, height: RowStyle.list.height, actions: actions, look: look)
            return Specimen(label: label, view: view, size: view.size)
        }
        return [
            hovered("under the pointer: Mark Done and its ⋯", inboxItems[3]), hovered("a question under the pointer: its ⋯ alone", inboxItems[1]),
        ].compactMap(\.self) + [
            menu("open", inboxItems[2]),
            menu("an approval: no Mark Done", inboxItems[0]),
            menu("a question: no Mark Done", inboxItems[1]),
            menu("snoozed until the next reply", inboxItems[5]),
            menu("snoozed until a time", inboxItems[6]),
            menu("a write under way", inboxWrites[2]),
        ]
    }
}
