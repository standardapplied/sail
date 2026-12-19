import AppKit
import SailShell

/// The composer's steps: what it holds and shows, a button of it clicked, an address typed into Link's sheet, and the text a post
/// carried. Its keys are typed and pressed as any others are (`type`, `press`), through the app's own events.
extension Driver {
    func performComposer(_ step: Step) async -> (Bool, String)? {
        let pane = shell.channels.pane
        if let facts = step.composerIs {
            let holds = await waitUntil(step.seconds ?? 5) { Set(facts).isSubset(of: pane.composerFacts) }
            return (holds, "the composer: \(pane.composerFacts.joined(separator: "; ").debugDescription); \(facts) wanted")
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
        return nil
    }
}
