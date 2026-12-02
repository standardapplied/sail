import AppKit
import SailControls
import SailLook

/// The conflict sheet: the workspace's file and the pane's text side by side, read-only, scrolling
/// together, opened at the first line that differs, each differing line barred in the gutter as the
/// pane's changed lines are. Keep Mine (in the error ink, outlined: it replaces theirs), Keep Theirs,
/// Cancel, all three outlined, none filled: no default, so ⏎ does nothing, and Esc cancels. A deleted
/// file offers Save Anyway and Discard instead. A file that changed again after Keep Mine says so. It
/// writes nothing itself, and follows a change of look while it is up.
@MainActor
final class ConflictSheet: NSWindow {
    enum Choice {
        case keepMine, keepTheirs, saveAnyway, discard, cancel
    }

    var onChoice: @MainActor (Choice) -> Void = { _ in }
    var look: Look {
        didSet { if look != oldValue { paint() } }
    }

    let theirsView = NSTextView(usingTextLayoutManager: true)
    let yoursView = NSTextView(usingTextLayoutManager: true)
    private(set) var buttons: [SailButton] = []
    private let root = NSView()
    private let heading: NSTextField
    private let detail: NSTextField
    private var heads: [NSTextField] = []
    private var rulers: [LineNumbers] = []
    private var scrolls: [QuietScrollView] = []
    private var syncing = false
    private let mono: LabelFont

    /// `theirsRead`: when the workspace's text was read, said beside it; `again` when Keep Mine met
    /// a newer file than the last sheet showed.
    init(name: String, theirs: String, theirsRead: Date, yours: String, deleted: Bool, again: Bool = false, look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        heading = NSTextField(labelWithString: deleted ? "\(name) was deleted on the workspace" : again ? "\(name) changed again on the workspace" : "\(name) changed on the workspace")
        detail = NSTextField(labelWithString: deleted ? "Save Anyway creates it again; Discard drops what you typed."
            : again ? "It changed again while you compared; this is what it holds now. Keep one version. The other is lost; nothing is merged."
            : "Keep one version. The other is lost; nothing is merged.")
        super.init(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: [.titled], backing: .buffered, defer: true)
        root.wantsLayer = true
        contentView = root
        heading.font = .systemFont(ofSize: Look.Step.title3.points, weight: .semibold)
        let lines = FilePane.differing(theirs, yours)
        let read = DateFormatter.localizedString(from: theirsRead, dateStyle: .none, timeStyle: .short)
        let theirsSide = side("Theirs", note: deleted ? "deleted" : "on the workspace, \(read)", text: theirs, in: theirsView, barred: lines.one)
        let yoursSide = side("Yours", note: "unsaved", text: yours, in: yoursView, barred: lines.other)
        let sides = NSStackView(views: [theirsSide, yoursSide])
        sides.distribution = .fillEqually
        sides.spacing = Look.Space.m
        let titles: [(String, ButtonKind, Choice)] = deleted
            ? [("Cancel", .secondary, .cancel), ("Discard", .secondary, .discard), ("Save Anyway", .destructiveQuiet, .saveAnyway)]
            : [("Cancel", .secondary, .cancel), ("Keep Theirs", .secondary, .keepTheirs), ("Keep Mine", .destructiveQuiet, .keepMine)]
        buttons = titles.map { title, kind, choice in
            let button = SailButton(title, kind: kind, look: look, target: self, action: #selector(chosen(_:)))
            button.tag = [Choice.keepMine, .keepTheirs, .saveAnyway, .discard, .cancel].firstIndex(of: choice) ?? 4
            button.keyEquivalent = ""
            return button
        }
        let actions = NSStackView(views: [buttons[0], NSView(), buttons[1], buttons[2]])
        actions.setHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [heading, detail, sides, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Look.Space.m
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sides.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40), actions.widthAnchor.constraint(equalTo: sides.widthAnchor),
        ])
        for scroll in scrolls {
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }
        paint()
        let first = min(lines.one.first ?? 1, lines.other.first ?? 1)
        for view in [theirsView, yoursView] { Self.scroll(view, toLine: first) }
    }

    /// The heading's words.
    var headingWords: String {
        heading.stringValue
    }

    private func side(_ title: String, note: String, text: String, in view: NSTextView, barred: IndexSet) -> NSView {
        let head = NSTextField(labelWithString: "\(title)  \(note)")
        head.font = .systemFont(ofSize: Look.Step.callout.points, weight: .semibold)
        heads.append(head)
        view.isEditable = false
        view.isRichText = false
        view.drawsBackground = false
        view.font = mono.font(12, .regular) as NSFont
        view.string = text
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        let scroll = QuietScrollView(look: look)
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let ruler = LineNumbers(scrollView: scroll, orientation: .verticalRuler)
        ruler.editor = view
        ruler.font = mono.font(11, .regular) as NSFont
        ruler.barred = barred
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        rulers.append(ruler)
        scrolls.append(scroll)
        let box = NSStackView(views: [head, scroll])
        box.orientation = .vertical
        box.alignment = .leading
        scroll.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        return box
    }

    private func paint() {
        root.layer?.backgroundColor = NSColor(Tint(look.surface)).cgColor
        heading.textColor = NSColor(look.text)
        detail.textColor = NSColor(look.textSecondary)
        heads.forEach { $0.textColor = NSColor(look.text) }
        for view in [theirsView, yoursView] {
            view.textColor = NSColor(look.text)
            view.paintSelection(look)
        }
        rulers.forEach { $0.look = look }
        scrolls.forEach { $0.look = look }
        buttons.forEach { $0.look = look }
    }

    static func scroll(_ view: NSTextView, toLine line: Int) {
        let text = view.string as NSString
        var location = 0
        for _ in 1 ..< max(line, 1) where location < text.length {
            location = NSMaxRange(text.lineRange(for: NSRange(location: location, length: 0)))
        }
        view.scrollRangeToVisible(NSRange(location: min(location, text.length), length: 0))
    }

    /// One side scrolled: the other follows to the same place.
    @objc private func scrolled(_ note: Notification) {
        guard !syncing, let moved = note.object as? NSClipView else { return }
        syncing = true
        defer { syncing = false }
        for scroll in scrolls where scroll.contentView !== moved {
            scroll.contentView.scroll(to: moved.bounds.origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    @objc private func chosen(_ sender: SailButton) {
        let choices: [Choice] = [.keepMine, .keepTheirs, .saveAnyway, .discard, .cancel]
        onChoice(choices.indices.contains(sender.tag) ? choices[sender.tag] : .cancel)
    }

    override func cancelOperation(_: Any?) {
        onChoice(.cancel)
    }

    /// ⏎ chooses nothing: neither version is the default.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { return }
        super.keyDown(with: event)
    }
}
