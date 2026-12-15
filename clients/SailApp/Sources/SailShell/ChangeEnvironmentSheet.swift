import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// Change Environment (`change-environment` of the V5 sheets), opened by either Change on the Environment page, and Set Up, the
/// same sheet for a channel not set up: a sheet on the window, 600 pt or, on a narrow window, the window less 12 pt each side, its
/// title; New Project's REPOSITORIES and SIZE (``RepositoryRows``); then the foot with what saving does, Cancel and Save Changes ⏎
/// (Set Up for a channel not set up), the one primary. Where the window is too short, everything over the foot scrolls. It draws
/// ``ChangeEnvironment`` and sends the person's edits there; Save Changes hands what to send over which tag to its host (``onSave``)
/// once, and its host hands back what came of it (``took(_:)``): a change made ends the sheet; a refusal stands under the field it
/// names, or over the foot in the server's words; the Environment changed since it was read stands over the foot as a warning
/// naming who changed it and when (``named``), with Start Over, the edits kept for Save Changes to send over theirs. Return saves
/// and Escape cancels; while a save is under way nothing in the sheet acts. Built whole by ``show()``; mirrored right to left.
@MainActor
package final class ChangeEnvironmentSheet: NSPanel, NSTextFieldDelegate {
    package static let width = 600.0, inset = Look.Space.m

    /// Sends the change over the tag, as the host's store sends it.
    var onSave: @MainActor (EnvironmentChange, String) -> Void = { _, _ in }
    /// Told when it ends, saved, cancelled or withdrawn.
    var onEnd: @MainActor () -> Void = {}

    var look: Look {
        didSet {
            guard look != oldValue else { return }
            for view in content.subviews { (view as? SailButton)?.look = look }
            rows.look = look
            scroll.look = look
            content.look = look
            show()
        }
    }

    package private(set) var model: ChangeEnvironment
    /// REPOSITORIES and SIZE.
    package let rows: RepositoryRows
    package let cancel: SailButton
    package let save: SailButton
    /// The warning or the refusal over the foot, while one stands.
    package private(set) var refusal: Banner?
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let footHelp = NSTextField(wrappingLabelWithString: "")
    private let body: SheetBody
    private let scroll: QuietScrollView
    private let content: SheetGround
    /// Who changed the Environment, by their id, and when, as the warning says it: the host's names and clock.
    private let named: @MainActor (ChannelEnvironment.Changed) -> (name: String, clock: String)
    private let titleFont: TitleFont
    private let mono: LabelFont
    private let direction: NSUserInterfaceLayoutDirection
    private let address: String
    private var sheetWidth: Double
    private var room: Double
    private var ended = false
    private var overflows = false

    /// The sheet for `model`, `width` wide and at most `room` tall, laid out in `direction`; a failure to reach the server is said
    /// at `address`, and who changed the Environment as `named` says.
    package init(
        _ model: ChangeEnvironment, width: Double, room: Double, direction: NSUserInterfaceLayoutDirection, address: String,
        named: @escaping @MainActor (ChannelEnvironment.Changed) -> (name: String, clock: String), look: Look, titleFont: TitleFont, mono: LabelFont
    ) {
        self.model = model
        self.named = named
        self.look = look
        self.titleFont = titleFont
        self.mono = mono
        self.direction = direction
        self.address = address
        sheetWidth = width
        self.room = room
        cancel = SailButton("Cancel", kind: .secondary, look: look, target: nil, action: nil)
        save = SailButton(model.setsUp ? EnvironmentWords.setUp : EnvironmentWords.saveChanges, kind: .primary, look: look, target: nil, action: nil)
        scroll = QuietScrollView(look: look)
        content = SheetGround(look: look)
        let body = SheetBody()
        self.body = body
        rows = RepositoryRows(in: body, direction: direction, look: look, mono: mono)
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        title = model.setsUp ? EnvironmentWords.setUpTitle : EnvironmentWords.changeTitle
        contentView = content
        scroll.documentView = body
        content.addSubview(scroll)
        body.addSubview(heading)
        for view in [footHelp, cancel, save] as [NSView] {
            content.addSubview(view)
        }
        for view in [content, scroll, body, heading, footHelp, cancel, save] as [NSView] {
            view.userInterfaceLayoutDirection = direction
        }
        rows.onEdit = { [weak self] edit in
            guard let self else { return }
            edit(&self.model.fields)
            show()
        }
        rows.onCommand = { [weak self] selector in self?.command(selector) ?? false }
        cancel.target = self
        cancel.action = #selector(cancelled(_:))
        save.target = self
        save.action = #selector(pressedSave(_:))
        save.shortcut("\r", mono: mono)
        show()
        initialFirstResponder = rows.urls.first?.field
    }

    /// The sheet fitted again to a window `width` and `room` now allow.
    func fit(width: Double, room: Double) {
        guard width != sheetWidth || room != self.room else { return }
        sheetWidth = width
        self.room = room
        show()
    }

    /// Draws what the model says, every frame set here.
    func show() {
        let column = sheetWidth - 2 * SheetMeasure.padding, x = SheetMeasure.padding, layout = self.layout
        heading.attributedStringValue = layout.titled(model.setsUp ? EnvironmentWords.setUpTitle : EnvironmentWords.changeTitle)
        var y = layout.place(heading, x: x, y: SheetMeasure.padding, width: column) + SheetMeasure.gap
        y = rows.repositories(model.fields, x: x, y: y, width: column, layout: layout) + SheetMeasure.gap
        y = rows.size(model.fields, x: x, y: y, width: column, layout: layout)
        y = overTheFoot(x: x, y: y, width: column) + SheetMeasure.padding
        rows.enable(!model.underWay)
        footHelp.attributedStringValue = layout.text(ChangeEnvironment.footHelp, .small, look.textTertiary, wraps: true)
        let foot = layout.foot(footHelp, buttons: [save, cancel])
        let shown = layout.frame(self, body: body, scroll: scroll, ground: content, fields: y, foot: foot, room: room)
        if y > shown, !overflows, isVisible { scroll.flashScrollers() }
        overflows = y > shown
        save.fly(model.underWay ? (model.setsUp ? EnvironmentWords.settingUp : EnvironmentWords.saving) : nil)
        save.isEnabled = model.saves || model.underWay
        cancel.isEnabled = !model.underWay
        layout.place(foot: footHelp, buttons: [save, cancel], top: shown, height: foot)
        chainKeys()
    }

    /// Over the foot: the warning that the Environment changed since it was read, with Start Over, or a refusal that names no
    /// field; where one stands, the fields scroll to it.
    private func overTheFoot(x: Double, y: Double, width: Double) -> Double {
        refusal?.removeFromSuperview()
        refusal = nil
        let banner: Banner
        if let said = model.fields.refused.first {
            banner = Banner(.error, title: said, line: model.fields.refused.count > 1 ? model.fields.refused.dropFirst().joined(separator: " ") : nil, look: look)
        } else if let theirs = model.theirs {
            let who = theirs.changed.map(named)
            let over = SailButton(EnvironmentWords.startOver, kind: .secondary, size: .small, look: look, target: self, action: #selector(startOver(_:)))
            over.isEnabled = !model.underWay
            banner = Banner(.warning, title: EnvironmentWords.changedSince, line: EnvironmentWords.changedBy(who?.name, at: who?.clock), action: over, look: look)
        } else {
            return y
        }
        banner.userInterfaceLayoutDirection = direction
        body.addSubview(banner)
        refusal = banner
        return layout.place(banner, x: x, y: y + SheetMeasure.gap, width: width)
    }

    /// Tab: each repository's URL and path, Add Repository, Custom's fields while shown, Start Over while shown, Cancel, Save.
    private func chainKeys() {
        let keys = rows.keys(model.fields)
        let over: [NSView] = refusal?.action.map { [$0] } ?? []
        let chain: [NSView] = keys.repositories + keys.custom + over + [cancel, save]
        for (at, view) in chain.enumerated() { view.nextKeyView = chain[(at + 1) % chain.count] }
    }

    /// What came of the save its host sent: a change made ends the sheet; a refusal, or the Environment changed since, is said;
    /// nothing while it is under way.
    func took(_ outcome: EnvironmentWrite.Outcome) {
        guard model.underWay else { return }
        switch outcome {
        case .underWay: return
        case .changed: return end()
        case let .refused(error), let .unconfirmed(error): model.refuse(error, at: address)
        case let .stale(theirs): model.outdated(by: theirs)
        }
        show()
        if let field = rows.refused(model.fields) {
            makeFirstResponder(field)
        } else if let refusal {
            body.scrollToVisible(refusal.frame)
        }
    }

    package func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        command(selector)
    }

    /// Return saves; Escape cancels, as Cancel does, which waits for a save under way.
    private func command(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): saveNow()
        case #selector(NSResponder.cancelOperation(_:)): cancelled(nil)
        default: return false
        }
        return true
    }

    package override func cancelOperation(_: Any?) {
        cancelled(nil)
    }

    package override func becomeKey() {
        super.becomeKey()
        if overflows { scroll.flashScrollers() }
    }

    @objc private func cancelled(_: Any?) {
        guard !model.underWay else { return }
        end()
    }

    @objc private func startOver(_: Any?) {
        guard !model.underWay else { return }
        model.startOver()
        show()
    }

    @objc private func pressedSave(_: Any?) {
        saveNow()
    }

    private func saveNow() {
        guard let sent = model.send() else { return }
        show()
        onSave(sent.change, sent.tag)
    }

    /// Ends it as Cancel does, when what it was opened over has gone; nothing once it ended.
    func withdraw() {
        end()
    }

    private func end() {
        guard !ended else { return }
        ended = true
        sheetParent?.endSheet(self)
        onEnd()
    }

    private var layout: SheetLayout {
        SheetLayout(width: sheetWidth, direction: direction, look: look, titleFont: titleFont)
    }
}

/// The fields the sheet scrolls, top to bottom.
@MainActor
final class SheetBody: NSView {
    override var isFlipped: Bool {
        true
    }
}
