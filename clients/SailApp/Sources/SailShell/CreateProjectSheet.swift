import AppKit
import SailAPI
import SailControls
import SailLook

/// New project (`createSheet` of `first-impressions-mockup.html`, section 6): a sheet on the
/// window, 600 pt or, on a narrow window, the window less 12 pt each side. NAME; REPOSITORIES, a row
/// each of the URL and the folder it is cloned to under `~/workspace/`, in mono and left to right
/// as paths read in any language, with × to remove it, and Add Repository; AGENTS, a check for each
/// harness the server knows, or why they could not be listed with Try Again; SIZE, Small to Custom,
/// Custom's three fields under it; then the foot with what comes next, Cancel and Create Project ⏎,
/// the one primary. Where the window is too short, everything over the foot scrolls, its scroller
/// shown a moment when it starts to. It draws ``NewProject`` and sends the person's edits there;
/// Create sends the definition once (``send``), and a refusal stands under the field it names or
/// over the foot. Return creates and Escape cancels; while the create is under way nothing in the
/// sheet acts. Built whole by ``show()``, every frame set there; mirrored right to left.
@MainActor
package final class CreateProjectSheet: NSPanel, NSTextFieldDelegate {
    static let width = 600.0, inset = Look.Space.m

    /// Sends the create and gives its answer: the host's client.
    var send: @MainActor (ProjectDefinition) async -> Result<DefinedProject, SailError> = { _ in .failure(.unreachable("nothing sends it")) }
    /// Asks the server's harnesses again and gives its answer: the host's client.
    var askAgents: @MainActor () async -> Result<KnownAgents, SailError> = { .failure(.unreachable("nothing asks them")) }
    /// Told the project's name once it is created, the sheet ended.
    var onCreated: @MainActor (String) -> Void = { _ in }
    /// Told when it ends, created, cancelled or withdrawn.
    var onEnd: @MainActor () -> Void = {}

    var look: Look {
        didSet {
            guard look != oldValue else { return }
            for view in body.subviews + content.subviews + [agentsAgain as NSView] {
                (view as? SailTextField)?.look = look
                (view as? SailButton)?.look = look
                (view as? AgentCheck)?.look = look
            }
            rows.look = look
            scroll.look = look
            content.look = look
            show()
        }
    }

    package private(set) var model: NewProject
    package let name: SailTextField
    /// REPOSITORIES and SIZE.
    package let rows: RepositoryRows
    package private(set) var checks: [AgentCheck] = []
    /// Try Again under AGENTS while the harnesses could not be listed: asks them again.
    package let agentsAgain: SailButton
    package let cancel: SailButton
    package let create: SailButton
    /// The refusal over the foot, while one stands.
    package private(set) var refusal: Banner?
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let agentsLabel = NSTextField(labelWithString: "")
    private let agentsHelp = NSTextField(wrappingLabelWithString: "")
    private let footHelp = NSTextField(wrappingLabelWithString: "")
    private let body: SheetBody
    private let scroll: QuietScrollView
    private let content: SheetGround
    private let titleFont: TitleFont
    private let mono: LabelFont
    private let direction: NSUserInterfaceLayoutDirection
    private let address: String
    private var sheetWidth: Double
    private var room: Double
    private var ended = false
    /// The fields ran past the room over the foot when last shown.
    private var overflows = false

    /// The sheet for `model`, `width` wide and at most `room` tall, laid out in `direction`; a
    /// failure to reach the server is said at `address`.
    init(_ model: NewProject, width: Double, room: Double, direction: NSUserInterfaceLayoutDirection, address: String, look: Look, titleFont: TitleFont, mono: LabelFont) {
        self.model = model
        self.look = look
        self.titleFont = titleFont
        self.mono = mono
        self.direction = direction
        self.address = address
        sheetWidth = width
        self.room = room
        name = SailTextField(label: "Name", placeholder: "", help: NewProject.nameHelp, look: look, mono: mono)
        agentsAgain = SailButton("Try Again", kind: .secondary, size: .small, look: look, target: nil, action: nil)
        cancel = SailButton("Cancel", kind: .secondary, look: look, target: nil, action: nil)
        create = SailButton("Create Project", kind: .primary, look: look, target: nil, action: nil)
        scroll = QuietScrollView(look: look)
        content = SheetGround(look: look)
        let body = SheetBody()
        self.body = body
        rows = RepositoryRows(in: body, direction: direction, look: look, mono: mono)
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        title = "New project"
        contentView = content
        scroll.documentView = body
        content.addSubview(scroll)
        let fields: [NSView] = [heading, name, agentsLabel, agentsHelp]
        for view in fields {
            body.addSubview(view)
        }
        for view in [footHelp, cancel, create] as [NSView] {
            content.addSubview(view)
        }
        for view in [content, scroll, body] as [NSView] + fields + [footHelp, cancel, create] {
            view.userInterfaceLayoutDirection = direction
        }
        wire()
        initialFirstResponder = name.field
        show()
    }

    private func wire() {
        name.field.delegate = self
        agentsAgain.target = self
        agentsAgain.action = #selector(listAgents(_:))
        rows.onEdit = { [weak self] edit in
            guard let self else { return }
            edit(&model.fields)
            show()
        }
        rows.onCommand = { [weak self] selector in self?.control(selector) ?? false }
        cancel.target = self
        cancel.action = #selector(cancelled(_:))
        create.target = self
        create.action = #selector(pressedCreate(_:))
        create.shortcut("\r", mono: mono)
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
        heading.attributedStringValue = layout.titled("New project")
        var y = layout.place(heading, x: x, y: SheetMeasure.padding, width: column) + SheetMeasure.gap
        name.error = model.nameRefused?.said
        name.remedy = model.nameRefused?.remedy
        y = layout.place(name, x: x, y: y, width: column) + SheetMeasure.gap
        y = rows.repositories(model.fields, x: x, y: y, width: column, layout: layout) + SheetMeasure.gap
        y = agents(x: x, y: y, width: column) + SheetMeasure.gap
        y = rows.size(model.fields, x: x, y: y, width: column, layout: layout)
        y = footRefusal(x: x, y: y, width: column) + SheetMeasure.padding
        name.isEnabled = !model.underWay
        rows.enable(!model.underWay)
        footHelp.attributedStringValue = layout.text(NewProject.footHelp, .small, look.textTertiary, wraps: true)
        let foot = layout.foot(footHelp, buttons: [create, cancel])
        let shown = layout.frame(self, body: body, scroll: scroll, ground: content, fields: y, foot: foot, room: room)
        if y > shown, !overflows, isVisible { scroll.flashScrollers() }
        overflows = y > shown
        create.fly(model.underWay ? "Creating" : nil)
        create.isEnabled = model.creates || model.underWay
        cancel.isEnabled = !model.underWay
        layout.place(foot: footHelp, buttons: [create, cancel], top: shown, height: foot)
        chainKeys()
    }

    /// AGENTS: a check for each harness, two to a line, and the help; or why none could be listed,
    /// with Try Again under it.
    private func agents(x: Double, y: Double, width: Double) -> Double {
        agentsLabel.attributedStringValue = layout.eyebrow("Agents", mono: mono)
        var y = layout.place(agentsLabel, x: x, y: y, width: width) + RepositoryRows.inner
        syncChecks()
        let half = ((width - RepositoryRows.rowGap) / 2).rounded(.down)
        for (at, check) in checks.enumerated() {
            check.checked = model.agents[at].checked
            check.isEnabled = !model.underWay
            let column = Double(at % 2), top = y + Double(at / 2) * (AgentCheck.height + RepositoryRows.rowGap)
            check.frame = layout.mirrored(NSRect(x: x + column * (half + RepositoryRows.rowGap), y: top, width: half, height: AgentCheck.height))
        }
        let lines = (checks.count + 1) / 2
        y += Double(lines) * AgentCheck.height + Double(max(lines - 1, 0)) * RepositoryRows.rowGap + (lines > 0 ? RepositoryRows.inner : 0)
        let unlisted = model.agentsUnlisted
        agentsHelp.attributedStringValue = layout.text(unlisted ?? NewProject.agentsHelp, .small, unlisted == nil ? look.textTertiary : Tint(look.error), wraps: true)
        y = layout.place(agentsHelp, x: x, y: y, width: width)
        guard unlisted != nil, model.agentsTryAgain else {
            agentsAgain.removeFromSuperview()
            return y
        }
        if agentsAgain.superview == nil { body.addSubview(agentsAgain) }
        agentsAgain.userInterfaceLayoutDirection = direction
        let again = agentsAgain.intrinsicContentSize
        agentsAgain.frame = layout.mirrored(NSRect(x: x, y: y + RepositoryRows.inner, width: Double(again.width), height: Double(again.height))).insetBy(dx: -Look.controlRoom, dy: -Look.controlRoom)
        return y + RepositoryRows.inner + Double(again.height)
    }

    /// A check for each harness listed, made again when they are listed again.
    private func syncChecks() {
        guard checks.map(\.label) != model.agents.map(\.display) else { return }
        for check in checks {
            check.removeFromSuperview()
        }
        checks = model.agents.enumerated().map { at, agent in
            let check = AgentCheck(agent.display, look: look)
            check.userInterfaceLayoutDirection = direction
            check.onToggle = { [weak self] checked in
                guard let self else { return }
                model.check(model.agents[at].name, checked)
                show()
            }
            body.addSubview(check)
            return check
        }
    }

    /// A refusal that names no field, over the foot; where it stands, the fields scroll to it.
    private func footRefusal(x: Double, y: Double, width: Double) -> Double {
        refusal?.removeFromSuperview()
        refusal = nil
        guard let said = model.fields.refused.first else { return y }
        let banner = Banner(.error, title: said, line: model.fields.refused.count > 1 ? model.fields.refused.dropFirst().joined(separator: " ") : nil, look: look)
        banner.userInterfaceLayoutDirection = direction
        body.addSubview(banner)
        refusal = banner
        return layout.place(banner, x: x, y: y + SheetMeasure.gap, width: width)
    }

    /// Tab: the name, each repository's URL and path, Add Repository, the agents' Try Again while
    /// shown, Custom's fields while shown, Cancel, Create Project.
    private func chainKeys() {
        let keys = rows.keys(model.fields)
        let again: [NSView] = agentsAgain.superview == nil ? [] : [agentsAgain]
        let chain: [NSView] = [name.field] + keys.repositories + again + keys.custom + [cancel, create]
        for (at, view) in chain.enumerated() { view.nextKeyView = chain[(at + 1) % chain.count] }
    }

    package func controlTextDidChange(_ note: Notification) {
        guard let changed = note.object as? NSTextField else { return }
        guard changed === name.field else { return }
        model.named(changed.stringValue)
        show()
    }

    package func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        control(selector)
    }

    /// Return creates; Escape cancels, as Cancel does, which waits for a create under way.
    private func control(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): createNow()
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

    /// The harnesses asked again; the answer drawn when it comes.
    @objc private func listAgents(_: Any?) {
        guard agentsAgain.busyWord == nil else { return }
        agentsAgain.fly("Listing")
        let ask = askAgents, address = self.address
        Task {
            let listed = await ask()
            agentsAgain.fly(nil)
            model.agentsListed(listed, at: address)
            show()
        }
    }

    @objc private func pressedCreate(_: Any?) {
        createNow()
    }

    /// The create sent last, its answer taken: what a test awaits.
    package private(set) var sending: Task<Void, Never>?

    /// The definition sent once; the answer taken when it comes.
    private func createNow() {
        guard let definition = model.send() else { return }
        show()
        let send = self.send
        sending = Task {
            let answer = await send(definition)
            answered(answer)
        }
    }

    private func answered(_ answer: Result<DefinedProject, SailError>) {
        switch answer {
        case let .success(created):
            end()
            onCreated(created.name)
        case let .failure(error):
            model.refuse(error, at: address)
            show()
            if model.nameRefused != nil {
                makeFirstResponder(name.field)
            } else if let field = rows.refused(model.fields) {
                makeFirstResponder(field)
            } else if let refusal {
                body.scrollToVisible(refusal.frame)
            }
        }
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

/// An agent's check (`.chk`): a 34 pt tile on the surface in a 1 pt edge, the box (the accent with
/// its check while chosen, an empty ring while not), then the harness's name. A click turns it,
/// while it is enabled; then the pointer over it turns its edge to ink and a press held on it takes
/// the pressed fill, as a secondary button's.
@MainActor
package final class AgentCheck: NSView {
    static let height = Look.Size.controlRegular, box = 14.0, padding = Look.Space.s

    var look: Look {
        didSet { needsDisplay = true }
    }

    package var checked = true {
        didSet { if checked != oldValue { needsDisplay = true } }
    }

    var isEnabled = true {
        didSet { if isEnabled != oldValue { needsDisplay = true } }
    }

    var onToggle: @MainActor (Bool) -> Void = { _ in }
    package let label: String
    private var hover: Hover?
    package var hovered: Bool {
        hover?.inside == true
    }

    /// A press is held on it, the pointer still over it.
    package private(set) var pressed = false {
        didSet { if pressed != oldValue { needsDisplay = true } }
    }

    /// Its tile's paint now: a secondary button's.
    package var paint: ButtonPaint {
        ButtonPaint(.secondary, ButtonState(enabled: isEnabled, hovered: hovered, pressed: pressed), look: look)
    }

    init(_ label: String, look: Look) {
        self.label = label
        self.look = look
        super.init(frame: .zero)
        hover = Hover(over: self) { [weak self] in self?.needsDisplay = true }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override var isFlipped: Bool {
        true
    }

    package override func draw(_: NSRect) {
        let leftToRight = userInterfaceLayoutDirection != .rightToLeft
        Draw.box(bounds, radius: Look.Corner.control, fill: paint.fill, edge: paint.edge)
        let x = leftToRight ? Self.padding : Double(bounds.width) - Self.padding - Self.box
        let box = NSRect(x: x, y: (Double(bounds.height) - Self.box) / 2, width: Self.box, height: Self.box)
        Draw.checkBox(box, checked: checked, radius: Look.Corner.mark, look: look)
        let words = NSAttributedString(string: label, attributes: [.font: NSFont.interface(.label), .foregroundColor: NSColor(look.text)])
        let size = words.size(), room = Double(bounds.width) - 3 * Self.padding - Self.box
        let textX = leftToRight ? Self.padding * 2 + Self.box : Double(bounds.width) - Self.padding * 2 - Self.box - min(Double(size.width), room)
        words.draw(with: NSRect(x: textX, y: (Double(bounds.height) - Double(size.height)) / 2, width: room, height: Double(size.height)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    package override func mouseDown(with event: NSEvent) {
        pressed = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
    }

    package override func mouseDragged(with event: NSEvent) {
        pressed = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
    }

    package override func mouseUp(with event: NSEvent) {
        pressed = false
        guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        checked.toggle()
        onToggle(checked)
    }
}
