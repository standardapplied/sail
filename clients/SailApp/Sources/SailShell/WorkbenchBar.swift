import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// What the bar says of the focused pane: where it is (and, a chat's, since when; a new chat's
/// workspace on its own menu), and a chat's state's word and mark.
struct BarWords: Equatable {
    var place = ""
    /// A new chat's workspace, said on the menu that moves it until its first message (1d).
    var workspace: String?
    var state: String?
    var mark = TabMark.none
}

/// What the drive reads of the bar (``WorkbenchView/barShown``).
package struct BarShown {
    package let up: NSButton
    package let folder: String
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
/// header, in the bar's own colour, so the bar is one surface across and a selected tab standing
/// over either part opens into the same colour: the panel's separator runs up through the bar, its
/// root's path at its leading edge, cut in its middle, Up One Level, Files and ⋯ at its end; the
/// line is cut before it. While a file is open beside the terminals, its header (``FileHeader``)
/// stands in the bar over the file pane's column, the pane's divider running up through the bar,
/// so the page has one header row: the line is cut first (at its end, whole on hover), then the
/// file's folder, its name last, and Close never leaves. Files and ⋯ moved under a still pointer
/// (Files 4 pt as the panel shows or hides) answer the pointer where they now are.
@MainActor
final class WorkbenchBar: NSView {
    static let height = 46.0, leading = 16.0, trailing = 12.0
    /// Files' gap before ⋯: the bar's 10 pt (`.phd`), 6 pt in the panel's header (`.seg`).
    static let filesGap = (closed: 10.0, open: 6.0)
    /// The widest a new chat's workspace menu grows, a long name cut at its end.
    static let workspaceWidest = 180.0
    /// View ▸ Show Files' key (Show Sidebar's on the other panes), declared once: the menu binds
    /// it and Files' tooltip names it, so the two cannot part.
    static let filesShortcut = (key: "s", modifiers: NSEvent.ModifierFlags([.control, .command]))
    static let filesKey = Shortcut.said(filesShortcut.key, control: filesShortcut.modifiers.contains(.control), command: filesShortcut.modifiers.contains(.command)) ?? ""

    let place = NSTextField(labelWithString: "")
    /// The line's words whole, on hover, only while the line is cut.
    let placeTip: Tooltip
    let glyph: StateGlyph
    let state = NSTextField(labelWithString: "")
    /// The files panel's root, its path in its header (``folder``).
    let root = NSTextField(labelWithString: "")
    /// The root's path whole, on hover, only while it is cut.
    let rootTip: Tooltip
    /// Up One Level, in the panel's header: off at the highest root the tree may have.
    let up: SailButton
    let files: SailButton
    let more: SailButton
    /// A new chat's workspace, its menu the person's own workspaces to move it to, after "in".
    let workspace: SailButton
    let inWords = NSTextField(labelWithString: "in")
    /// The new chat's workspace in full, while its menu's name is cut.
    let workspaceTip: Tooltip
    /// The open file's header, over its pane's column; nil while no file pane shows.
    var fileHeader: FileHeader? {
        didSet {
            guard fileHeader !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let fileHeader {
                fileHeader.userInterfaceLayoutDirection = userInterfaceLayoutDirection
                addSubview(fileHeader)
            }
            needsLayout = true
            needsDisplay = true
        }
    }

    /// The file pane's column under the bar, in the bar's own coordinates.
    var fileColumn: FileColumn? {
        didSet {
            guard fileColumn != oldValue else { return }
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Where the file pane stands under the bar: from `minX` to `maxX`, and the x of its divider's
    /// line, none while it covers the terminals.
    struct FileColumn: Equatable {
        var minX: Double
        var maxX: Double
        var line: Double?
    }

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

    /// The folder the files panel shows, named in its header.
    var folder = "" {
        didSet {
            guard folder != oldValue else { return }
            root.stringValue = folder
            rootTip.text = folder
            needsLayout = true
        }
    }

    /// The files panel's width while it shows under the bar's trailing end; nil while it does not.
    var panel: Double? {
        didSet {
            guard panel != oldValue else { return }
            root.isHidden = panel == nil
            up.isHidden = panel == nil
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Its parts lay out as it does: ⋯'s menu is laid out in its direction and Files' icon shows
    /// the panel on its side. The labels are set against its leading edge, whatever slack their
    /// frames have, where ``inkSpan(of:width:)`` measures their ink from.
    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view in subviews {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            for label in [place, root, state] {
                label.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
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
        workspaceTip = Tooltip("", look: ink.look, mono: nil)
        up = SailButton(icon: .up, label: "Up One Level", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        files = SailButton(icon: .panel, label: "Show Files", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        more = SailButton(icon: .more, label: "More", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        workspace = SailButton("", kind: .quiet, size: .small, popUp: true, look: ink.look, target: MenuOpener.shared, action: #selector(MenuOpener.open(_:)))
        super.init(frame: .zero)
        workspace.isHidden = true
        wantsLayer = true
        place.font = .systemFont(ofSize: Look.Step.callout.points)
        place.lineBreakMode = .byTruncatingTail
        placeTip.onlyWhenCut = true
        placeTip.attach(to: place, saying: "")
        state.font = .systemFont(ofSize: Look.Step.footnote.points)
        root.font = ink.mono.font(Look.Step.micro.points, .medium)
        root.lineBreakMode = .byTruncatingMiddle
        root.isHidden = true
        up.isHidden = true
        place.alignment = .left
        root.alignment = .left
        state.alignment = .left
        rootTip.onlyWhenCut = true
        rootTip.attach(to: root, saying: "")
        workspaceTip.onlyWhenCut = true
        workspaceTip.attach(to: workspace, saying: "")
        files.says(menuKey: Self.filesKey, mono: ink.mono)
        inWords.font = place.font
        inWords.isHidden = true
        for view in [inWords, workspace, place, glyph, state, root, up, files, more] as [NSView] {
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
        inWords.textColor = place.textColor
        state.textColor = NSColor(ink.look.textSecondary)
        root.textColor = NSColor(ink.look.textSecondary)
        placeTip.look = ink.look
        rootTip.look = ink.look
        workspaceTip.look = ink.look
        glyph.look = ink.look
        up.look = ink.look
        files.look = ink.look
        more.look = ink.look
        workspace.look = ink.look
        needsDisplay = true
    }

    func show(_ words: BarWords) {
        if let title = words.workspace, workspace.title != title {
            workspace.title = title
            workspaceTip.text = title
        }
        workspace.isHidden = words.workspace == nil
        inWords.isHidden = workspace.isHidden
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
    /// panel's header, Up One Level the same gap before Files and its root's path 15 pt past its
    /// separator and at least 12 pt before Up;
    /// then the open file's header over its pane's column, 12 pt in from its side, to 12 pt before
    /// the panel's separator or Files' gap before Files, whichever comes first;
    /// then the line from the leading edge, 16 pt in, as one phrase (1a): where it runs, then the
    /// state's glyph 10 pt after its words and the state's word 6 pt after the glyph. Every gap
    /// is counted from the words' ink, not the labels' padding nor a letter's side bearing, so
    /// it holds for any word and either direction. The line gives way first, cut at its end, and
    /// the state stays whole. Right to left, mirrored.
    override func layout() {
        super.layout()
        let before = [up.frame, files.frame, more.frame, fileHeader?.frame ?? .zero]
        defer { if [up.frame, files.frame, more.frame, fileHeader?.frame ?? .zero] != before { Hover.read(under: self, at: Hover.pointer(in: window, placed: pointer)) } }
        let width = Double(bounds.width), middle = Self.height / 2
        func put(_ view: NSView, _ rect: NSRect) {
            let frame = mirrored(rect)
            if view.frame != frame { view.frame = frame }
        }
        func label(_ view: NSTextField, inkAt x: Double, width: Double) -> Double {
            let size = view.fittingSize, ink = inkSpan(of: view, width: width)
            put(view, NSRect(x: x - ink.start, y: middle - Double(size.height) / 2, width: max(0, width), height: Double(size.height)))
            return x - ink.start + ink.end
        }
        func button(_ button: SailButton, endingAt end: Double) -> Double {
            let size = button.intrinsicContentSize
            put(button, button.frame(forAlignmentRect: NSRect(x: end - Double(size.width), y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height))))
            return end - Double(size.width)
        }
        let gap = panel == nil ? Self.filesGap.closed : Self.filesGap.open
        let filesStart = button(files, endingAt: button(more, endingAt: width - Self.trailing) - gap)
        let segment = panel.map { width - $0 }
        if let segment {
            let upStart = button(up, endingAt: filesStart - gap)
            _ = label(root, inkAt: segment + 15, width: min(Double(root.fittingSize.width), upStart - 12 - segment - 15 + 2 * ChatInk.labelPadding))
        }
        let trailing = segment.map { $0 - 12 } ?? filesStart - Self.filesGap.closed
        let column = fileColumn.map { column in
            let start = mirrored(NSRect(x: column.minX, y: 0, width: column.maxX - column.minX, height: 0))
            return (start: Double(start.minX), end: Double(start.maxX))
        }
        if let fileHeader, let column {
            let start = max(column.start + 12, Self.leading), end = min(column.end - 12, trailing)
            put(fileHeader, NSRect(x: start, y: 0, width: max(end - start, 0), height: Self.height - Look.hairline))
        }
        let glyphWidth = glyph.isHidden ? 0 : glyph.side, stateWidth = state.isHidden ? 0 : Double(state.fittingSize.width)
        let stateRoom = glyphWidth + stateWidth + (glyphWidth > 0 && stateWidth > 0 ? 6 : 0)
        let end = min(trailing, column.map { $0.start - 15 } ?? trailing) - (stateRoom > 0 ? stateRoom + 10 : 0)
        var lead = Self.leading
        if !workspace.isHidden {
            lead = label(inWords, inkAt: lead, width: Double(inWords.fittingSize.width)) + 4
            workspace.widest = max(0, min(Self.workspaceWidest, (end - lead) / 2))
            let size = workspace.intrinsicContentSize
            put(workspace, workspace.frame(forAlignmentRect: NSRect(x: lead, y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height))))
            lead += Double(size.width) + 6
        }
        let placeWidth = min(Double(place.fittingSize.width), end - lead)
        place.isHidden = placeWidth < 40
        let wordsEnd = label(place, inkAt: lead, width: placeWidth)
        var x = place.isHidden ? lead : wordsEnd + 10
        if !glyph.isHidden {
            put(glyph, NSRect(x: x, y: middle - glyph.side / 2, width: glyph.side, height: glyph.side))
            x += glyph.side + 6
        }
        if !state.isHidden { _ = label(state, inkAt: x, width: stateWidth) }
    }

    private func mirrored(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// Where `label`'s ink starts and ends, from its frame's leading edge, laid out `width` wide:
    /// past its padding, at the ink of its words, or of as many as fit and the ellipsis it cuts
    /// them with. The ink, not the advance: a letter's side bearing would put what is beside it
    /// a point off. Right to left the words are set against the frame's right edge, so the ink
    /// nearest the leading edge is their last letter's and the trailing one their first's.
    private func inkSpan(of label: NSTextField, width: Double) -> (start: Double, end: Double) {
        let room = width - 2 * ChatInk.labelPadding, words = label.attributedStringValue
        let ellipsis = NSAttributedString(string: "…", attributes: words.length > 0 ? words.attributes(at: 0, effectiveRange: nil) : [:])
        let line = CTLineCreateWithAttributedString(words)
        let cut: CTLineTruncationType = label.lineBreakMode == .byTruncatingMiddle ? .middle : .end
        let shown = CTLineCreateTruncatedLine(line, room, cut, CTLineCreateWithAttributedString(ellipsis)) ?? line
        let bounds = CTLineGetBoundsWithOptions(shown, .useGlyphPathBounds), advance = min(room, Double(CTLineGetTypographicBounds(shown, nil, nil, nil)))
        let ink = bounds.isNull ? (0.0, 0.0) : (Double(bounds.minX), Double(bounds.maxX))
        let span = userInterfaceLayoutDirection == .rightToLeft ? (advance - ink.1, advance - ink.0) : ink
        return (ChatInk.labelPadding + span.0, ChatInk.labelPadding + span.1)
    }

    /// Its hairline along the foot; over the panel, the panel's separator up the bar's full height,
    /// and over a file pane beside the terminals, its divider's line.
    override func draw(_: NSRect) {
        if let line = fileColumn?.line {
            NSColor(ink.look.separator).setFill()
            NSRect(x: line, y: 0, width: 1, height: Self.height).fill()
        }
        if let panel {
            let segment = mirrored(NSRect(x: Double(bounds.width) - panel, y: 0, width: panel, height: Self.height))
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
        bar.up.target = self
        bar.up.action = #selector(filesUp)
        bar.more.target = self
        bar.more.action = #selector(openTabMenu)
        return bar
    }

    /// The bar says the selected tab's focused pane, and the files panel's header while it shows.
    func showBar() {
        bar.isHidden = model.tabs.isEmpty
        guard let tab = model.selectedTab else { return showFileHeader(of: nil) }
        if let pane = model.panes[tab.focused], pane.form == .newChat { bar.workspace.menu = workspaceMenu(for: pane) }
        bar.show(barWords(of: tab))
        bar.showFiles(filesCommand, shown: filesPanelShown)
        let view = filesPanelShown ? tabViews[tab.id] : nil
        if let files = view?.files {
            bar.folder = files.tree.rootName
            bar.up.isEnabled = files.upOff == nil
            bar.up.why = files.upOff
        }
        bar.panel = view.flatMap { $0.files == nil ? nil : filesSpan(in: $0).width }
        showFileHeader(of: tabViews[tab.id])
    }

    /// The selected tab's open file's header in the bar over its pane's column, while the pane
    /// shows; its divider's line drawn up through the bar while it stands beside the terminals.
    private func showFileHeader(of view: TabView?) {
        guard let view, let pane = view.filePane, !pane.isHidden else {
            bar.fileHeader = nil
            bar.fileColumn = nil
            return
        }
        let column = bar.convert(pane.frame, from: view)
        let line = view.fileDivider.isHidden ? nil : Double(bar.convert(view.fileDivider.frame, from: view).midX) - 0.5
        bar.fileHeader = pane.header
        bar.fileColumn = WorkbenchBar.FileColumn(minX: Double(column.minX), maxX: Double(column.maxX), line: line)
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

    /// What the drive reads of the bar: Up One Level and the root it heads, Files and what it says,
    /// ⋯, the line's, Up's, Files' and ⋯'s boxes in
    /// the bar (their alignment rects: a button's frame holds its halo's room past its box, so two
    /// buttons a few points apart overlap by their frames), the panel's header's width and the
    /// shown panel's under it, and whether the selected tab's room starts under the bar.
    package var barShown: BarShown {
        layoutSubtreeIfNeeded()
        let files = bar.files, view = model.selectedTab.flatMap { tabViews[$0.id] }
        let panel = view?.files.flatMap { $0.isHidden ? nil : Double($0.frame.width) }
        return BarShown(
            up: bar.up, folder: bar.folder, files: files, more: bar.more, words: files.why ?? files.title, held: files.held, hidden: bar.isHidden, bounds: bar.bounds,
            parts: [bar.place, bar.up, files, bar.more].filter { !$0.isHidden }.map { $0.alignmentRect(forFrame: $0.frame) }, panel: bar.panel, panelBelow: panel,
            under: view.map { $0.frame.minY >= bar.frame.maxY - 0.5 } ?? false
        )
    }

    /// ⋯ opens the selected tab's menu from its trailing corner, as the strip's count does: ⋯
    /// stands at the window's trailing edge.
    @objc func openTabMenu() {
        guard let tab = model.selectedTab else { return }
        MenuOpener.open(tabMenu(for: tab.id), fromTrailingCornerOf: bar.more)
    }
}
