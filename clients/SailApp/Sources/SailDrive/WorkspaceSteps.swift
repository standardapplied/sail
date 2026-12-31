import AppKit
import SailControls
import SailPanels
import SailShell

/// The drive's steps on New workspace, the sheet over the window (``NewWorkspaceSheet``): what it says, read from its form; its title
/// typed as a person types it; and its buttons and its fields' menus pressed as VoiceOver presses them.
extension Driver {
    func performNewWorkspace(_ step: Step) async -> (Bool, String)? {
        let asking = { self.shell.channels.newWorkspace.flatMap { $0.panel.sheetParent == nil ? nil : $0 } }
        if let wanted = step.newWorkspaceIs {
            let facts = { asking().map(Self.facts) ?? ["closed"] }
            let says = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (says, "New workspace: " + facts().joined(separator: ", ") + "; \(wanted) wanted")
        }
        if let title = step.newWorkspaceType {
            guard await waitUntil(step.seconds ?? 5, { asking()?.panel.firstResponder is NSTextView }), let up = asking() else {
                return (false, "New workspace is not up with its title holding the keys")
            }
            for character in title {
                key(character)
                await Task.yield()
            }
            let typed = await waitUntil(step.seconds ?? 5) { up.form.title.hasSuffix(title) }
            return (typed, "New workspace's title holds \(up.form.title.debugDescription)")
        }
        if let title = step.newWorkspaceClick {
            guard await waitUntil(step.seconds ?? 5, { asking() != nil }), let up = asking() else { return (false, "New workspace is not up") }
            if let question = up.question {
                guard let button = [question.confirm, question.cancel].first(where: { $0.title == title }) else { return (false, "the question of leaving it offers no \(title)") }
                return await press(button, named: title)
            }
            guard let id = Self.controls[title] else { return (false, "New workspace has no \(title)") }
            return await press(id, titled: title, on: up, within: step.seconds ?? 5)
        }
        return nil
    }

    /// The control `id` of `up` pressed as VoiceOver presses it, once it is there and on.
    private func press(_ id: String, titled title: String, on up: NewWorkspaceSheet, within seconds: Double) async -> (Bool, String) {
        NSApp.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        var found: AnyObject?
        let on = await waitUntil(seconds) {
            found = ShellIDs.element(id, in: up.panel)
            return found?.isAccessibilityEnabled?() == true
        }
        guard on, let element = found else { return (false, "New workspace's \(title) is \(found == nil ? "not there" : "off")") }
        let pressed = element.accessibilityPerformPress?() == true
        return (pressed, "pressed New workspace's \(title)")
    }

    private static let controls = [
        NewWorkspaceWords.create: FormIDs.primary, FormWords.cancel: FormIDs.cancel, NewWorkspaceWords.channel: NewWorkspaceIDs.channel,
        NewWorkspaceWords.template: NewWorkspaceIDs.template, NewWorkspaceWords.host: NewWorkspaceIDs.host,
    ]

    /// New workspace as the drive reads it, a fact each.
    private static func facts(of asking: NewWorkspaceSheet) -> [String] {
        let form = asking.form
        var facts = [form.busy ? "Creating" : form.creates ? "Create on" : "Create off", "title \(form.title)"]
        if let channel = form.channels.first(where: { $0.id == form.channel }) { facts.append("channel \(channel.name)") }
        if let template = form.templates.first(where: { $0.id == form.template }) { facts.append("template \(template.title)") }
        if let host = form.hosts.first(where: { $0.id == form.host }) { facts.append("host \(host.title)") }
        facts += ([form.refusal] + form.refusals.values.map(Optional.some)).compactMap { $0.map { "says " + $0.lines.joined(separator: " ") } }
        if let question = asking.question { facts.append("asks \(question.window.title)") }
        return facts
    }
}
