import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// What the bar says of the focused pane: where it is (and, a chat's, since when), and a chat's
/// state's word and mark.
struct BarWords: Equatable {
    var place = ""
    var state: String?
    var mark = TabMark.none
}

/// What the drive reads of the bar (``WorkbenchView/barShown``).
package struct BarShown {
    package let files: NSButton
    package let more: NSButton
    package let words: String
    package let held: Bool
    package let hidden: Bool
    package let bounds: NSRect
    package let parts: [NSRect]
    package let panel: Double?
    package let panelBelow: Double?
    package let under: Bool
}

/// The bar over every tab, 46 pt: one quiet line saying what the focused pane is and where (its
/// state's glyph and word after a chat's), then Files and ⋯ (the tab's menu) at the trailing end.
/// While the files panel shows, the bar's trailing `panel` points, over the panel, are the panel's
/// header: its separator runs up through the bar, its folder's name at its leading edge, Files and
/// ⋯ at its end; the line is cut before it. Files and ⋯ moved under a still pointer (Files 4 pt
/// as the panel shows or hides) answer the pointer where they now are.
@MainActor
final class WorkbenchBar: NSView {
    static let height = 46.0, leading = 16.0, trailing = 12.0
    /// Files' gap before ⋯: the bar's 10 pt (`.phd`), 6 pt in the panel's header (`.seg`).
    static let filesGap = (closed: 10.0, open: 6.0)
    /// View ▸ Show Files' key, which Files' tooltip names.
    static let filesKey = Shortcut.said("s", control: true, command: true) ?? ""

    let place = NSTextField(labelWithString: "")
    /// The line's words whole, on hover, only while the line is cut.
    let placeTip: Tooltip
    let glyph: StateGlyph
    let state = NSTextField(labelWithString: "")
    /// The files panel's folder, named in its header.
    let root = NSTextField(labelWithString: "")
    /// The folder's name whole, on hover, only while the header cuts it.
    let rootTip: Tooltip
    let files: SailButton
    let more: SailButton
    /// Where the pointer is in the window, when the one holding the bar knows better than the
    /// window server (a test); nil, the window server says.
    var pointer: (@MainActor () -> NSPoint?)?
    private var ink: ChatInk

    /// Painted in place, so its buttons keep their hover and tooltips through a change of look.
    var look: Look {
        get { ink.look }
        set {
            guard newValue != ink.look else { return }
            ink = ChatInk(look: newValue, mono: ink.mono)
            paint()
        }
    }

    /// The files panel's width while it shows under the bar's trailing end; nil while it does not.
    var panel: Double? {
        didSet {
            guard panel != oldValue else { return }
            root.isHidden = panel == nil
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Its parts lay out as it does: ⋯'s menu is laid out in its direction and Files' icon shows
    /// the panel on its side.
    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view in subviews {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
            needsDisplay = true
        }
    }

    init(ink: ChatInk) {
        self.ink = ink
        glyph = StateGlyph(side: 10, look: ink.look)
        placeTip = Tooltip("", look: ink.look, mono: nil)
        rootTip = Tooltip("", look: ink.look, mono: nil)
        files = SailButton(icon: .panel, label: "Show Files", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        more = SailButton(icon: .more, label: "More", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        place.font = .systemFont(ofSize: Look.Step.callout.points)
        place.lineBreakMode = .byTruncatingTail
        placeTip.onlyWhenCut = true
        placeTip.attach(to: place, saying: "")
        state.font = .systemFont(ofSize: Look.Step.footnote.points)
        root.font = ink.mono.font(Look.Step.micro.points, .medium)
        root.lineBreakMode = .byTruncatingTail
        root.isHidden = true
        rootTip.onlyWhenCut = true
        rootTip.attach(to: root, saying: "")
        files.says(menuKey: Self.filesKey, mono: ink.mono)
        for view in [place, glyph, state, root, files, more] as [NSView] {
            addSubview(view)
        }
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    private func paint() {
        layer?.backgroundColor = NSColor(ink.look.canvas).cgColor
        place.textColor = NSColor(ink.look.textTertiary)
        state.textColor = NSColor(ink.look.textSecondary)
        root.textColor = NSColor(ink.look.textSecondary)
        placeTip.look = ink.look
        rootTip.look = ink.look
        glyph.look = ink.look
        files.look = ink.look
        more.look = ink.look
        needsDisplay = true
    }

    func show(_ words: BarWords) {
        place.stringValue = words.place
        placeTip.text = words.place
        state.stringValue = words.state ?? ""
        state.isHidden = words.state == nil
        glyph.mark = words.mark
        glyph.isHidden = words.mark == .none
        needsLayout = true
    }

    /// Files says what View ▸ ⌃⌘S says: the item's title, or, off, its reason; held pressed while
    /// the files show.
    func showFiles(_ command: (title: String, enabled: Bool, reason: String?), shown: Bool) {
        if files.title != command.title { files.title = command.title }
        files.isEnabled = command.enabled
        files.why = command.reason
        files.held = shown
    }

    /// The trailing edge's controls first, ⋯ 12 pt in and Files ``filesGap`` before it; then the
    /// panel's header, its folder's name 14 pt past its separator; then the line from the leading
    /// edge as one phrase (1a): where it runs, then the state's glyph 10 pt after its words and the
    /// state's word 6 pt after the glyph, counted from the ink, not the labels' padding. The line
    /// gives way first, cut at its end, and the state stays whole. Right to left, mirrored.
    override func layout() {
        super.layout()
        let before = [files.frame, more.frame]
        defer { if [files.frame, more.frame] != before { Hover.read(under: self, at: Hover.pointer(in: window, placed: pointer)) } }
        let width = Double(bounds.width), middle = Self.height / 2
        func put(_ view: NSView, _ rect: NSRect) {
            let frame = mirrored(rect)
            if view.frame != frame { view.frame = frame }
        }
        func label(_ view: NSView, x: Double, width: Double) {
            let size = view.fittingSize
            put(view, NSRect(x: x, y: middle - Double(size.height) / 2, width: max(0, width), height: Double(size.height)))
        }
        func button(_ button: SailButton, endingAt end: Double) -> Double {
            let size = button.intrinsicContentSize
            put(button, button.frame(forAlignmentRect: NSRect(x: end - Double(size.width), y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height))))
            return end - Double(size.width)
        }
        let gap = panel == nil ? Self.filesGap.closed : Self.filesGap.open
        let filesStart = button(files, endingAt: button(more, endingAt: width - Self.trailing) - gap)
        let segment = panel.map { width - $0 }
        if let segment { label(root, x: segment + 14, width: min(Double(root.fittingSize.width), filesStart - 8 - segment - 14)) }
        let glyphWidth = glyph.isHidden ? 0 : glyph.side, stateWidth = state.isHidden ? 0 : Double(state.fittingSize.width)
        let stateRoom = glyphWidth + stateWidth + (glyphWidth > 0 && stateWidth > 0 ? 6 : 0)
        let end = (segment.map { $0 - 12 } ?? filesStart - 10) - (stateRoom > 0 ? stateRoom + 10 : 0)
        let placeWidth = min(Double(place.fittingSize.width), end - Self.leading)
        place.isHidden = placeWidth < 40
        label(place, x: Self.leading, width: placeWidth)
        var x = (place.isHidden ? Self.leading : Self.wordsEnd(place, width: placeWidth)) + 10
        if !glyph.isHidden {
            put(glyph, NSRect(x: x, y: middle - glyph.side / 2, width: glyph.side, height: glyph.side))
            x += glyph.side + 6
        }
        if !state.isHidden { label(state, x: x - ChatInk.labelPadding, width: stateWidth) }
    }

    private func mirrored(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// Where `label`'s ink ends, laid out `width` wide from the leading edge: past its padding, at
    /// the ink of its words, or of as many as fit and the ellipsis it cuts them with. The ink, not
    /// the advance: an ellipsis's side bearing would put the glyph a point further off.
    private static func wordsEnd(_ label: NSTextField, width: Double) -> Double {
        let room = width - 2 * ChatInk.labelPadding, words = label.attributedStringValue
        let ellipsis = NSAttributedString(string: "…", attributes: words.length > 0 ? words.attributes(at: 0, effectiveRange: nil) : [:])
        let line = CTLineCreateWithAttributedString(words)
        let shown = CTLineCreateTruncatedLine(line, room, .end, CTLineCreateWithAttributedString(ellipsis)) ?? line
        let ink = CTLineGetBoundsWithOptions(shown, .useGlyphPathBounds)
        return leading + ChatInk.labelPadding + min(room, ink.isNull ? 0 : Double(ink.maxX))
    }

    /// Its hairline along the foot; the panel's header on the panel's surface, its separator up
    /// the bar's full height.
    override func draw(_: NSRect) {
        if let panel {
            let segment = mirrored(NSRect(x: Double(bounds.width) - panel, y: 0, width: panel, height: Self.height))
            NSColor(Tint(ink.look.surface)).setFill()
            segment.fill()
            NSColor(ink.look.separator).setFill()
            let edge = userInterfaceLayoutDirection == .rightToLeft ? Double(segment.maxX) - Look.hairline : Double(segment.minX)
            NSRect(x: edge, y: 0, width: Look.hairline, height: Self.height).fill()
        }
        NSColor(ink.look.separator).setFill()
        NSRect(x: 0, y: Self.height - Look.hairline, width: bounds.width, height: Look.hairline).fill()
    }
}

/// The workbench's one bar (``WorkbenchBar``): the selected tab's focused pane said in one quiet
/// line, its workspace's files and the tab's menu at its trailing end. Every tab shows it, This
/// Mac's too with Files off, so a terminal never moves as the selection does; split panes share
/// it, saying the focused one.
extension WorkbenchView {
    /// The bar, its buttons wired: made once, repainted in place on a change of look.
    func makeBar() -> WorkbenchBar {
        let bar = WorkbenchBar(ink: ChatInk(look: look, mono: labels))
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: WorkbenchBar.height)
        bar.autoresizingMask = [.width]
        bar.isHidden = model.tabs.isEmpty
        bar.files.target = self
        bar.files.action = #selector(pressFiles)
        bar.more.target = self
        bar.more.action = #selector(openTabMenu)
        return bar
    }

    /// The bar says the selected tab's focused pane, and the files panel's header while it shows.
    func showBar() {
        bar.isHidden = model.tabs.isEmpty
        guard let tab = model.selectedTab else { return }
        bar.show(barWords(of: tab))
        bar.showFiles(filesCommand, shown: filesPanelShown)
        let files = filesPanelShown ? tabViews[tab.id]?.files : nil
        if let files, bar.root.stringValue != files.tree.rootName {
            bar.root.stringValue = files.tree.rootName
            bar.rootTip.text = files.tree.rootName
        }
        bar.panel = files == nil ? nil : FilesPanel.width
    }

    /// A chat's own words; a workspace's terminal its agent (if it runs one), workspace and
    /// project; one of this Mac's its workspace and that workspace's folder ("sail · ~/workspace/sail").
    func barWords(of tab: Tab) -> BarWords {
        if let chat = chats[tab.focused] { return chat.barWords }
        let pane = model.panes[tab.focused]
        switch pane?.place {
        case let .workspace(project, name): return BarWords(place: ([pane?.agent?.display, name, project].compactMap(\.self)).joined(separator: " · "))
        case .thisMac:
            guard case let .local(workspace)? = workspace(of: tab) else { return BarWords() }
            return BarWords(place: LocalWords.bar(workspace))
        case nil: return BarWords()
        }
    }

    /// What the drive reads of the bar: Files and what it says, ⋯, the line's, Files' and ⋯'s boxes in
    /// the bar (their alignment rects: a button's frame holds its halo's room past its box, so two
    /// buttons a few points apart overlap by their frames), the panel's header's width and the
    /// shown panel's under it, and whether the selected tab's room starts under the bar.
    package var barShown: BarShown {
        layoutSubtreeIfNeeded()
        let files = bar.files, view = model.selectedTab.flatMap { tabViews[$0.id] }
        let panel = view?.files.flatMap { $0.isHidden ? nil : Double($0.frame.width) }
        return BarShown(
            files: files, more: bar.more, words: files.why ?? files.title, held: files.held, hidden: bar.isHidden, bounds: bar.bounds,
            parts: [bar.place, files, bar.more].filter { !$0.isHidden }.map { $0.alignmentRect(forFrame: $0.frame) }, panel: bar.panel, panelBelow: panel,
            under: view.map { $0.frame.minY >= bar.frame.maxY - 0.5 } ?? false
        )
    }

    /// ⋯ opens the selected tab's menu laid out as the bar is, its edge 2 pt under ⋯'s box as the
    /// kit's ⋯ hangs one, but from the box's trailing corner, as the strip's count does: ⋯ stands at
    /// the window's trailing edge, where a menu hung from its leading corner runs past a screen the
    /// window fills and macOS moves it.
    @objc func openTabMenu() {
        guard let tab = model.selectedTab else { return }
        let menu = tabMenu(for: tab.id), more = bar.more, corner = MenuOpener.corner(under: more)
        menu.userInterfaceLayoutDirection = more.userInterfaceLayoutDirection
        let insets = more.alignmentRectInsets, box = Double(more.bounds.width) - Double(insets.left) - Double(insets.right)
        let past = box - Double(menu.size.width), x = Double(corner.x) + (more.userInterfaceLayoutDirection == .rightToLeft ? -past : past)
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: Double(corner.y)), in: more)
    }
}
