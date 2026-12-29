import AppKit
import SailControls
import SailDesign
import SailLook
import SailPanels

/// What the template's edit session shows: since when it is edited, Save and Discard each on, off or in flight, a banner under its
/// bar (a save refused or failed in the server's words; a template that stopped, with Start), and what it says in the terminal's
/// place while there is none to show.
package struct TemplateSessionShows: Equatable {
    package enum Button: Equatable {
        case on, off, flying
    }

    /// Words in the terminal's place, and the action under them; or, `starting`, the template opening, which Sail's mark says
    /// with `title` as its one line (``MarkLoader``).
    package struct Said: Equatable {
        package let title: String
        package let body: String
        package let action: String?
        package let starting: Bool

        package init(_ title: String, body: String = "", action: String? = nil, starting: Bool = false) {
            self.title = title
            self.body = body
            self.action = action
            self.starting = starting
        }
    }

    package var since: String
    package var save = Button.on
    package var discard = Button.on
    package var notice: EnvironmentFacts.Notice?
    /// The banner offers Start.
    package var starts = false
    package var said: Said?

    package init(since: String, save: Button = .on, discard: Button = .on, notice: EnvironmentFacts.Notice? = nil, starts: Bool = false, said: Said? = nil) {
        self.since = since
        self.save = save
        self.discard = discard
        self.notice = notice
        self.starts = starts
        self.said = said
    }
}

/// The template's edit session in the place of the Environment page (`template-edit` of the V5 sheets): a bar as tall as a pane's
/// header saying what is edited and since when, Discard and Save at its end, over the template's terminal, which its owner gives it
/// (``terminal``); a banner between them when it has something to say; and words in the terminal's place while there is none.
/// Neither button holds a key: Save is pressed, never typed. Mirrored right to left.
@MainActor
package final class TemplateSession: NSView {
    var onSave: @MainActor () -> Void = {}
    var onDiscard: @MainActor () -> Void = {}
    /// Start pressed on the banner of a template that stopped.
    var onStart: @MainActor () -> Void = {}
    /// The action under the words in the terminal's place pressed.
    var onAction: @MainActor () -> Void = {}

    var look: Look {
        didSet {
            guard look != oldValue else { return }
            save.look = look
            discard.look = look
            let shown = shows
            shows = nil
            shown.map(show)
            needsDisplay = true
        }
    }

    package private(set) var shows: TemplateSessionShows?
    package let save: SailButton
    package let discard: SailButton
    package private(set) var banner: Banner?
    package private(set) var state: EmptyState?
    /// Sail's mark in the terminal's place, while the template opens.
    package private(set) var starting: MarkLoader?
    /// The template's terminal, under the bar and the banner; hidden while words stand in its place.
    package var terminal: NSView? {
        didSet {
            guard terminal !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let terminal { addSubview(terminal, positioned: .below, relativeTo: nil) }
            terminal?.isHidden = shows?.said != nil
            needsLayout = true
        }
    }

    private let title = NSTextField(labelWithString: "")
    private let since = NSTextField(labelWithString: "")
    private let titleFont: TitleFont

    package init(look: Look, titleFont: TitleFont) {
        self.look = look
        self.titleFont = titleFont
        discard = SailButton(TemplateWords.discard, kind: .secondary, size: ChannelHeaderMeasure.control, look: look, target: nil, action: nil)
        save = SailButton(TemplateWords.save, kind: .primary, size: ChannelHeaderMeasure.control, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        (save.target, save.action) = (self, #selector(saved(_:)))
        (discard.target, discard.action) = (self, #selector(discarded(_:)))
        for view in [title, since, discard, save] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(TemplateWords.template)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The session as `shows` says, its banner and its words made again only when they change.
    package func show(_ shows: TemplateSessionShows) {
        guard shows != self.shows else { return }
        let before = self.shows
        self.shows = shows
        title.attributedStringValue = Draw.text(TemplateWords.template, .interface(ChannelHeaderMeasure.title), look.text)
        since.attributedStringValue = Draw.text(shows.since, .interface(ChannelHeaderMeasure.word), look.textSecondary)
        Self.set(save, shows.save, flying: TemplateWords.saving)
        Self.set(discard, shows.discard, flying: TemplateWords.discarding)
        if before == nil || before?.notice != shows.notice || before?.starts != shows.starts {
            banner?.leave()
            banner = shows.notice.map { notice in
                let start = shows.starts ? SailButton(TemplateWords.start, kind: .secondary, size: .small, look: look, target: self, action: #selector(started(_:))) : nil
                return Banner(notice.tone, title: notice.title, line: notice.line, bold: false, action: start, look: look)
            }
            banner.map { addSubview($0) }
            if before != nil { banner?.arrived() }
        }
        if before == nil || before?.said != shows.said {
            state?.removeFromSuperview()
            starting?.removeFromSuperview()
            state = shows.said.flatMap { said in
                guard !said.starting else { return nil }
                let action = said.action.map { Kit.EmptyAction($0) { [weak self] in self?.acted(nil) } }
                return EmptyState(title: said.title, body: said.body, action: action, look: look, titleFont: titleFont)
            }
            starting = shows.said.flatMap { $0.starting ? MarkLoader(starting: $0.title, waitsOn: PanelWords.waitingForServer, look: look) : nil }
            state.map { addSubview($0) }
            starting.map { addSubview($0) }
        }
        terminal?.isHidden = shows.said != nil
        direct()
        needsLayout = true
    }

    private static func set(_ button: SailButton, _ shows: TemplateSessionShows.Button, flying: String) {
        button.isEnabled = shows != .off
        button.fly(shows == .flying ? flying : nil)
    }

    /// What it says, a line each, as the drive reads it: "Template", since when, "Discard on", "Discard off" or "Discarding", the
    /// same of Save, its banner by its tone ("info · title · line") and "Start" where it offers it, then the words in the terminal's
    /// place and their action, or "terminal" where it holds one.
    package var said: [String] {
        guard let shows else { return [] }
        let button = { (title: String, button: TemplateSessionShows.Button, flying: String) in
            switch button {
            case .on: "\(title) on"
            case .off: "\(title) off"
            case .flying: flying
            }
        }
        var said = [TemplateWords.template, shows.since, button(TemplateWords.discard, shows.discard, TemplateWords.discarding), button(TemplateWords.save, shows.save, TemplateWords.saving)]
        said += shows.notice.map { [["\($0.tone)", $0.title, $0.line].compactMap(\.self).joined(separator: " · ")] } ?? []
        if shows.starts { said.append(TemplateWords.start) }
        said += shows.said.map { [$0.title, $0.body, $0.action].compactMap(\.self).filter { !$0.isEmpty } } ?? (terminal == nil ? [] : ["terminal"])
        return said
    }

    @objc private func saved(_: Any?) {
        onSave()
    }

    @objc private func discarded(_: Any?) {
        onDiscard()
    }

    @objc private func started(_: Any?) {
        onStart()
    }

    @objc private func acted(_: Any?) {
        onAction()
    }

    /// Its banner and its words laid out in its direction.
    private func direct() {
        for view in [banner, state].compactMap(\.self) as [NSView] {
            Self.direct(view, userInterfaceLayoutDirection)
        }
    }

    private static func direct(_ view: NSView, _ direction: NSUserInterfaceLayoutDirection) {
        view.userInterfaceLayoutDirection = direction
        for child in view.subviews {
            direct(child, direction)
        }
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            direct()
            needsLayout = true
        }
    }

    /// How tall its bar is: a pane's header.
    package static let bar = ChannelHeaderMeasure.height
    static let inset = Look.Space.l

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), bar = Self.bar, rightToLeft = userInterfaceLayoutDirection == .rightToLeft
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
            let room = max(width - 2 * Self.inset, 0), height = banner.height(width: room)
            banner.frame = NSRect(x: Self.inset, y: bar + Self.inset, width: room, height: height)
            top = bar + 2 * Self.inset + height
        }
        let under = NSRect(x: 0, y: top, width: width, height: max(Double(bounds.height) - top, 0))
        if let terminal, terminal.frame != under { terminal.frame = under }
        state?.centre(in: under, widest: max(width - 2 * Look.Space.x3l, 0))
        if let starting, starting.frame != under { starting.frame = under }
    }

    override package func draw(_: NSRect) {
        let bar = Self.bar
        NSColor(Tint(look.surface)).setFill()
        NSRect(x: 0, y: 0, width: Double(bounds.width), height: bar).fill()
        NSColor(Tint(look.palette.background)).setFill()
        NSRect(x: 0, y: bar, width: Double(bounds.width), height: max(Double(bounds.height) - bar, 0)).fill()
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: bar - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}
