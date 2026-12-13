import AppKit
import SailAPI
import SailControls
import SailLook
import SailShell

/// V5's Edit Template, drawn by the app's own session (``TemplateSession``) and sheets (``TemplateEdit``): the session's bar over
/// the template's terminal (a labelled stand-in: the terminal draws nothing headless) in each state, what it says in the terminal's
/// place when the edit is no longer the person's; the Save Template sheet with its note's rule as the kit keeps it, in flight and
/// refused; Discard's question; and Take Over's.
@MainActor
extension GalleryEntry {
    static let templateEdit = GalleryEntry(name: "template-edit", title: "Edit Template", columns: 2, specimens: templateEdits)

    static let sessionWide = 944.0, sessionTall = 300.0

    static func templateEdits(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        typealias Shows = TemplateSessionShows
        let since = TemplateWords.since("14:02")
        func session(_ label: String, _ shows: Shows, terminal: Bool = true, rightToLeft: Bool = false) -> Specimen {
            let view = TemplateSession(look: look, titleFont: titleFont)
            if terminal { view.terminal = TerminalStandIn(look: look) }
            view.show(shows)
            return Specimen(label: label, view: view, size: NSSize(width: sessionWide, height: sessionTall), rightToLeft: rightToLeft)
        }
        func sheet(_ label: String, _ made: Sheet, typed: String? = nil, keys: Bool = true, rightToLeft: Bool = false, then: (Sheet) -> Void = { _ in }) -> Specimen {
            if let typed {
                made.field?.field.stringValue = typed
                TemplateEdit.noted(made)
            }
            then(made)
            let content = made.laidOut()
            return Specimen(label: label, view: content, size: content.frame.size, rightToLeft: rightToLeft) { window in
                guard keys, let field = made.field?.field, field.isEnabled else { return }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.count, length: 0)
            }
        }
        let save = { TemplateEdit.save(keeping: "v5", look: look, mono: mono, titleFont: titleFont) }
        let discard = { TemplateEdit.discard(since: "14:02", version: "v5", look: look, titleFont: titleFont) }
        let note = "Postgres 16 and the seed data"
        let notEditor = TemplateRefused(.save(note: note), .refused(Refusal(code: .known(.forbidden), message: "Only the person who opened this edit saves or discards it: take it over first.")))
        let failed = EnvironmentFacts.Notice(.error, "The template could not be saved: its disk is full.", line: TemplateWords.keptAndOpen)
        let stopped = EnvironmentFacts.Notice(.info, TemplateWords.stoppedLeftAlone, line: TemplateWords.startToGoOn)
        let notRunning = EnvironmentFacts.Notice(.info, TemplateWords.stopped, line: TemplateWords.startKept)
        return [
            session("the edit session: its bar over the template’s terminal", Shows(since: since)),
            session("saving: in flight, the terminal ended with the template", Shows(since: since, save: .flying, discard: .off, said: .init(TemplateWords.savingYours, body: TemplateWords.terminalEndsWith)), terminal: false),
            session("discarding: in flight", Shows(since: since, save: .off, discard: .flying, said: .init(TemplateWords.discardingYours)), terminal: false),
            session("save failed: the server’s sentence, the edit still open", Shows(since: since, notice: failed)),
            session("discard refused: the server’s words under the bar", Shows(since: since, notice: .init(.error, "This edit is being saved."))),
            session("left alone 2 hours: the template stopped, the edit kept; only Start starts it", Shows(since: TemplateWords.since("14:02", stopped: true), notice: stopped, starts: true), terminal: false),
            session("stopped by a take-over: only Start starts it", Shows(since: TemplateWords.since("15:10", stopped: true), notice: notRunning, starts: true), terminal: false),
            session("while Sail does not ask the server: nothing acts", Shows(since: since, save: .off, discard: .off)),
            session("running again by no press here: the terminal waits for one", Shows(since: since, said: .init(TemplateWords.running, action: TemplateWords.openTerminal)), terminal: false),
            session(
                "taken over while you type: the terminal ends, and why",
                Shows(since: "", save: .off, discard: .off, said: .init(TemplateWords.tookOver("Grace"), body: TemplateWords.theirsNow("Grace", since: "15:10"), action: TemplateWords.showEnvironment)),
                terminal: false
            ),
            session(
                "ended elsewhere: saved from the box",
                Shows(since: "", save: .off, discard: .off, said: .init(TemplateWords.endedElsewhere, body: TemplateWords.ended(was: "v5", now: "v6"), action: TemplateWords.showEnvironment)),
                terminal: false
            ),
            session(
                "no longer an admin",
                Shows(since: "", save: .off, discard: .off, said: .init(TemplateWords.noLongerYours, body: TemplateWords.onlyAdmins, action: TemplateWords.showEnvironment)), terminal: false
            ),
            session("right to left", Shows(since: since), rightToLeft: true),
            sheet("Save Template: empty, Save off", save()),
            sheet("a note typed", save(), typed: note),
            sheet("over 200 characters: Save off", save(), typed: String(repeating: "Postgres 16 and the seed data, ", count: 7)),
            sheet("no letter or digit: Save off", save(), typed: "— · —"),
            sheet("saving: in flight", save(), typed: note, keys: false) { TemplateEdit.fly($0, TemplateWords.saving) },
            sheet("refused: the server’s sentence", save(), typed: note) { TemplateEdit.refuse($0, notEditor) },
            sheet("Discard: what is lost", discard(), keys: false),
            sheet("Discard: in flight", discard(), keys: false) { TemplateEdit.fly($0, TemplateWords.discarding) },
            sheet("Take Over, for another admin", TemplateEdit.takeOver(from: "Grace", since: "14:02", look: look, titleFont: titleFont), keys: false),
            sheet("right to left, a note that breaks the rule", save(), typed: "— · —", rightToLeft: true),
        ]
    }
}

/// What stands for the template's terminal in a gallery: `TerminalPane` draws nothing headless.
@MainActor
final class TerminalStandIn: NSView {
    private let words = NSTextField(wrappingLabelWithString: "")

    init(look: Look) {
        super.init(frame: .zero)
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        words.attributedStringValue = NSAttributedString(string: "The template’s terminal (TerminalPane: it draws nothing headless, so this stands in for it)", attributes: [
            .font: NSFont.interface(.small), .foregroundColor: NSColor(look.textTertiary), .paragraphStyle: centred,
        ])
        addSubview(words)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        let room = max(Double(bounds.width) - 2 * Look.Space.x3l, 0), tall = Double(words.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: 1000)).height ?? 0)
        words.frame = NSRect(x: Look.Space.x3l, y: ((Double(bounds.height) - tall) / 2).rounded(), width: room, height: tall)
    }
}
