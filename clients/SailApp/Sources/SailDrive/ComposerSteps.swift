import AppKit
import SailShell

/// The composer's steps: what it holds and shows, whom its `@` list offers, a button of it clicked, an address typed into Link's
/// sheet, and what a post and a new thread carried. Its keys are typed and pressed as any others are (`type`, `press`), through the app's own events.
extension Driver {
    func performComposer(_ step: Step) async -> (Bool, String)? {
        let pane = shell.channels.pane
        if let facts = step.composerIs {
            let holds = await waitUntil(step.seconds ?? 5) { Set(facts).isSubset(of: pane.composerFacts) }
            return (holds, "the composer: \(pane.composerFacts.joined(separator: "; ").debugDescription); \(facts) wanted")
        }
        if let names = step.composerLists {
            let listed = { pane.mentionList ?? [] }
            let says = await waitUntil(step.seconds ?? 5) { listed() == names }
            return (says, "the composer's @ list offers \(listed()); \(names) wanted")
        }
        if let title = step.composerClick {
            shell.channels.layoutSubtreeIfNeeded()
            guard let button = pane.composerButton(title) else { return (false, "the composer shows no \(title): \(pane.composerFacts.first ?? "")") }
            return (await click(button), "clicked \(title) in the composer")
        }
        if let text = step.composerLinkType {
            let up = await waitUntil(step.seconds ?? 5) { pane.linkSheet?.field != nil }
            guard up, let sheet = pane.linkSheet, let field = sheet.field else { return (false, "Link's sheet is not up") }
            return await typeIn(text, into: field, named: "the address", of: sheet.window, seconds: step.seconds ?? 5)
        }
        if let text = step.channelsPosted {
            let posted = await waitUntilAsync(step.seconds ?? 10) { await GoldenDesk.shared.posted() == text }
            return (posted, "the newest post carried \((await GoldenDesk.shared.posted() ?? "nothing").debugDescription); \(text.debugDescription) wanted")
        }
        if let facts = step.channelsPostedIs { return await sent(to: "/messages", is: facts, within: step.seconds ?? 10) }
        if let facts = step.channelsStartedIs { return await sent(to: "/threads", is: facts, within: step.seconds ?? 10) }
        return nil
    }

    /// Whether the newest post to a route ending in `suffix` carried exactly `facts`, within `seconds`.
    private func sent(to suffix: String, is facts: [String], within seconds: Double) async -> (Bool, String) {
        let carried = await waitUntilAsync(seconds) { await GoldenDesk.shared.sent(to: suffix) == facts.sorted() }
        return (carried, "the newest post to …\(suffix) carried \(await GoldenDesk.shared.sent(to: suffix) ?? ["nothing"]); \(facts.sorted()) wanted")
    }
}
