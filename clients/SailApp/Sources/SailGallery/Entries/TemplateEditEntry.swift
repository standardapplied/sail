import AppKit
import SailControls
import SailLook

/// V5's Edit Template, for the owner's eye before it is built: the edit session's bar over the template's terminal (a labelled
/// stand-in: the terminal draws nothing headless), its states; the Save Template sheet with its note's rule, in flight and
/// refused; Discard's question; Take Over's question; and what an edit left alone says.
@MainActor
extension GalleryEntry {
    static let templateEdit = GalleryEntry(name: "template-edit", title: "Edit Template", columns: 2, specimens: templateEdits)

    static let sessionWide = 944.0, sessionTall = 300.0

    static func templateEdits(look: Look, mono: LabelFont) -> [Specimen] {
        guard let titleFont = try? TitleFont(directory: Gallery.fonts) else { return [] }
        func session(_ label: String, _ state: EditSession.State, width: Double = sessionWide, rightToLeft: Bool = false) -> Specimen {
            let view = EditSession(state, look: look, mono: mono)
            return Specimen(label: label, view: view, size: NSSize(width: width, height: sessionTall), rightToLeft: rightToLeft)
        }
        func sheet(_ label: String, _ made: Sheet, typed: String? = nil, keys: Bool = true, rightToLeft: Bool = false) -> Specimen {
            if let typed { made.field?.field.stringValue = typed }
            let content = made.laidOut()
            return Specimen(label: label, view: content, size: content.frame.size, rightToLeft: rightToLeft) { window in
                guard keys, let field = made.field?.field, field.isEnabled else { return }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.count, length: 0)
            }
        }
        func save(_ said: Sheet.Said = Sheet.Said(), flying: Bool = false, enabled: Bool = true) -> Sheet {
            let field = SailTextField(label: "Note", placeholder: "What changed", help: TemplateWords.noteRule, look: look, mono: mono)
            let made = Sheet(
                title: "Save Template", body: "Saves your changes as v6. New threads start from v6; threads that have a computer keep v5.", field: field, confirm: "Save",
                kind: .primary, look: look, titleFont: titleFont
            )
            made.say(error: said.error, remedy: said.remedy, help: said.help ?? TemplateWords.noteRule)
            made.confirm.isEnabled = enabled
            if flying {
                made.confirm.fly("Saving")
                made.cancel.isEnabled = false
                field.isEnabled = false
            }
            return made
        }
        func discard(flying: Bool = false) -> Sheet {
            let made = Sheet(
                title: "Discard Your Changes?",
                body: "Everything done in the template since 14:02 is thrown away: what was installed, the files changed and the settings. The template stays at v5.",
                confirm: "Discard Changes", kind: .destructive, look: look, titleFont: titleFont
            )
            if flying {
                made.confirm.fly("Discarding")
                made.cancel.isEnabled = false
            }
            return made
        }
        let takeOver = Sheet(
            title: "Take Over the Template?",
            body: "Grace is editing it since 14:02. Taking over ends her session; what she changed stays in the template, for you to save or discard.",
            confirm: "Take Over", kind: .primary, look: look, titleFont: titleFont
        )
        return [
            session("the edit session: its bar over the template’s terminal", .editing),
            session("saving: in flight", .saving),
            session("discarding: in flight", .discarding),
            session("save refused: the server’s sentence, the edit still open", .refused),
            session("left alone 2 hours: the template stopped, the edit kept", .stopped),
            session("right to left", .editing, rightToLeft: true),
            sheet("Save Template: empty, Save off", save(enabled: false)),
            sheet("a note typed", save(), typed: "Postgres 16 and the seed data"),
            sheet("over 200 characters: Save off", save(Sheet.Said(error: TemplateWords.noteTooLong), enabled: false), typed: String(repeating: "Postgres 16 and the seed data, ", count: 7)),
            sheet("no letter or digit: Save off", save(Sheet.Said(error: TemplateWords.noteNoWord), enabled: false), typed: "— · —"),
            sheet("saving: in flight", save(flying: true), typed: "Postgres 16 and the seed data", keys: false),
            sheet("refused: the server’s sentence", save(Sheet.Said(error: "You are no longer editing the template: Grace took it over at 15:10.")), typed: "Postgres 16 and the seed data"),
            sheet("Discard: what is lost", discard(), keys: false),
            sheet("Discard: in flight", discard(flying: true), keys: false),
            sheet("Take Over, for another admin", takeOver, keys: false),
            sheet("right to left, Save refused", save(Sheet.Said(error: TemplateWords.noteNoWord)), typed: "— · —", rightToLeft: true),
        ]
    }
}

/// What the edit session's words say.
enum TemplateWords {
    static let noteRule = "1 to 200 characters, with at least one letter or digit."
    static let noteTooLong = "A note is at most 200 characters."
    static let noteNoWord = "A note needs at least one letter or digit."
}

/// The template's edit session in the place of the Environment page: a bar as tall as a pane's header saying what is edited
/// and since when, Discard and Save at its end, over the template's terminal, here a labelled stand-in.
@MainActor
final class EditSession: NSView {
    enum State {
        case editing, saving, discarding, refused, stopped
    }

    private let look: Look
    private let title = NSTextField(labelWithString: "")
    private let since = NSTextField(labelWithString: "")
    private let discard: SailButton
    private let save: SailButton
    private let stands = NSTextField(wrappingLabelWithString: "")
    private let banner: Banner?

    init(_ state: State, look: Look, mono _: LabelFont) {
        self.look = look
        discard = SailButton("Discard", kind: .secondary, size: ChannelHeaderMeasure.control, look: look, target: nil, action: nil)
        save = SailButton("Save", kind: .primary, size: ChannelHeaderMeasure.control, look: look, target: nil, action: nil)
        banner = switch state {
        case .refused:
            Banner(.error, title: "The template could not be saved: its disk is full.", line: "Your changes are kept and the edit stays open.", bold: false, look: look)
        case .stopped:
            Banner(
                .info, title: "The template stopped after 2 hours with no terminal open.", line: "Your changes are kept. Start it to go on editing.", bold: false,
                action: SailButton("Start", kind: .secondary, size: .small, look: look, target: nil, action: nil), look: look
            )
        default: nil
        }
        super.init(frame: .zero)
        title.attributedStringValue = Draw.text("Template", .interface(ChannelHeaderMeasure.title), look.text)
        since.attributedStringValue = Draw.text(state == .stopped ? "Editing since 14:02 · stopped" : "Editing since 14:02", .interface(ChannelHeaderMeasure.word), look.textSecondary)
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        stands.attributedStringValue = NSAttributedString(string: "The template’s terminal (TerminalPane: it draws nothing headless, so this stands in for it)", attributes: [
            .font: NSFont.interface(.small), .foregroundColor: NSColor(look.textTertiary), .paragraphStyle: centred,
        ])
        stands.isHidden = state == .stopped
        switch state {
        case .saving:
            save.fly("Saving")
            discard.isEnabled = false
        case .discarding:
            discard.fly("Discarding")
            save.isEnabled = false
        case .editing, .refused, .stopped: break
        }
        for view in [title, since, discard, save, stands] as [NSView] {
            addSubview(view)
        }
        banner.map(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    private var bar: Double {
        ChannelHeaderMeasure.height
    }

    override func layout() {
        super.layout()
        let width = Double(bounds.width), rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        func reading(_ rect: NSRect) -> NSRect {
            rightToLeft ? NSRect(x: width - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height)) : rect
        }
        func fitting(_ label: NSTextField) -> NSSize {
            let size = label.cell?.cellSize ?? .zero
            return NSSize(width: ceil(size.width), height: ceil(size.height))
        }
        var end = width - ChannelHeaderMeasure.trailing
        for button in [save, discard] {
            let size = button.intrinsicContentSize
            let box = NSRect(x: end - Double(size.width), y: ((bar - Double(size.height)) / 2).rounded(.down), width: Double(size.width), height: Double(size.height))
            button.frame = button.frame(forAlignmentRect: reading(box))
            end = Double(box.minX) - ChannelHeaderMeasure.gap
        }
        let named = fitting(title), said = fitting(since)
        title.frame = reading(NSRect(x: ChannelHeaderMeasure.leading, y: ((bar - Double(named.height)) / 2).rounded(.down), width: Double(named.width), height: Double(named.height)))
        let after = ChannelHeaderMeasure.leading + Double(named.width) + ChannelHeaderMeasure.gap
        since.frame = reading(NSRect(x: after, y: ((bar - Double(said.height)) / 2).rounded(.down), width: min(Double(said.width), max(0, end - after)), height: Double(said.height)))
        var top = bar
        if let banner {
            let inset = Look.Space.l, height = banner.height(width: width - 2 * inset)
            banner.frame = NSRect(x: inset, y: bar + inset, width: width - 2 * inset, height: height)
            top = bar + inset + height
        }
        let room = width - 2 * Look.Space.x3l, tall = Double(stands.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: 1000)).height ?? 0)
        stands.frame = NSRect(x: Look.Space.x3l, y: top + ((Double(bounds.height) - top - tall) / 2).rounded(), width: room, height: tall)
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.palette.background)).setFill()
        NSRect(x: 0, y: bar, width: Double(bounds.width), height: Double(bounds.height) - bar).fill()
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: bar - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}
