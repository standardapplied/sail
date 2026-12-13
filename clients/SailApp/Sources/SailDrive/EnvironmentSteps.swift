import AppKit
import Foundation
import SailControls
import SailShell

/// The drive's steps on a channel's Environment: what its page says, and the Change Environment sheet typed into and clicked as a
/// person does and read as facts.
extension Driver {
    func performEnvironment(_ step: Step) async -> (Bool, String)? {
        let pane = shell.channels.environment
        let sheet = { pane.sheet.flatMap { $0.sheetParent == nil ? nil : $0 } }
        if let lines = step.environmentSays {
            let says = await waitUntil(step.seconds ?? 10) { Set(lines).isSubset(of: pane.page.said) }
            return (says, "the Environment says \(pane.page.said); \(lines) wanted")
        }
        if let pick = step.environmentSheetType, pick.count == 2 {
            guard let up = sheet(), let field = Self.field(pick[0], in: up.rows) else { return (false, "Change Environment shows no field \(pick[0])") }
            let typed = await typeIn(pick[1], into: field, named: pick[0], of: up, seconds: step.seconds ?? 5)
            return (typed.0, typed.1 + "; " + Self.facts(of: up).joined(separator: ", "))
        }
        if let title = step.environmentSheetClick {
            guard let up = sheet(), let content = up.contentView, let found = Self.target(title, in: content, rows: up.rows) else { return (false, "Change Environment shows no \(title)") }
            guard await click(found.view, at: found.point) else { return (false, "\(title) could not be clicked") }
            return (true, "clicked \(title)")
        }
        if let wanted = step.environmentSheetIs {
            let facts = { sheet().map { Self.facts(of: $0) } ?? ["closed"] }
            let found = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (found, "Change Environment: " + facts().joined(separator: ", "))
        }
        return nil
    }

    /// Change Environment as the drive reads it, a fact each.
    private static func facts(of sheet: ChangeEnvironmentSheet) -> [String] {
        let model = sheet.model, primary = sheet.save.title
        var facts = ["open", sheet.title, sheet.save.isEnabled && sheet.save.busyWord == nil ? "\(primary) on" : "\(primary) off", model.fields.size.rawValue]
        for (at, field) in sheet.rows.urls.enumerated() {
            facts += ["url \(at + 1) \(field.field.stringValue)", "path \(at + 1) \(sheet.rows.paths[at].field.stringValue)"]
            if let refused = sheet.rows.paths[at].error { facts.append("path \(at + 1) refused \(refused)") }
            if let refused = field.error { facts.append("url \(at + 1) refused \(refused)") }
        }
        if let banner = sheet.refusal {
            facts.append("\(banner.tone == .warning ? "warning" : "refused") \(banner.said.string.components(separatedBy: "\n").first ?? "")")
            if banner.action?.title == "Start Over" { facts.append("Start Over offered") }
        }
        if let busy = sheet.save.busyWord { facts.append(busy) }
        return facts
    }
}
