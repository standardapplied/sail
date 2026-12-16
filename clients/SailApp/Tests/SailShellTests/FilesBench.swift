import AppKit
import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import SailTerminalWire
import Testing

/// A workspace's files stage (``FilesStage``) standing in a view of a test's own, its host: the stage's panel, a file over it and
/// the stage's drops are the app's own, laid as a thread's Files lay them (the tree filling it, the file in front over it), and
/// what the stage asks of its host (who is signed in, where downloads land, how waits pass, whether a slide is seen, where a paste
/// goes) is what the test sets. What the host is told is kept, for a test to read.
@MainActor
final class FilesBench: NSView, FilesStageHost {
    /// The workspace the bench's files are of.
    static let project = "harbor", workspace = "dock"

    /// The stage, made once the bench, its host, is.
    private(set) var stage: FilesStage!
    /// Where the stage keeps what a person chose (the Markdown mode).
    let defaults: UserDefaults
    /// The stage's drops and downloads, said as a thread's Files say them.
    let toasts: ToastStack
    var filesTickets: (any TicketSource)?
    var filesDoor: Door {
        .runner(filesTickets ?? FilesPanel.Unsigned())
    }
    var filesRoots: [String: FileName] = [:]
    var reconnectWait: @Sendable (Duration) async throws -> Void = Support.unending
    var dropWait: @Sendable (Duration) async throws -> Void = Support.unending {
        didSet { toasts.clock = .waiting(dropWait) }
    }

    var downloadsFolder = FileManager.default.temporaryDirectory.appending(path: "sail-bench-downloads").path
    var windowSeen: @MainActor (NSWindow?) -> Bool = { _ in false }
    var startWorkspace: @MainActor (_ project: String, _ name: String) async -> [String]? = { _, _ in nil }
    var showInFinder: @MainActor ([String]) -> Void = { _ in }
    /// What Paste in Terminal pastes into; nil, none.
    var pasted: (@MainActor (String) -> Void)?
    /// How many times the stage asked for its head to be said again, and to be dismissed.
    private(set) var headsChanged = 0, dismissed = 0
    /// Each drop the stage told landed, by the names its items have now.
    private(set) var landed: [[FileName]] = []

    var look: Look {
        didSet {
            stage.look = look
            toasts.look = look
        }
    }

    init(door: FakeRunnerDoor?, look: Look = .light, defaults: UserDefaults? = nil, home: String = NSHomeDirectory()) throws {
        self.look = look
        let mono = try LabelFont(directory: LookTests.fonts), titles = try TitleFont(directory: LookTests.fonts)
        self.defaults = defaults ?? Support.defaults()
        toasts = ToastStack(look: look, clock: .waiting(Support.unending))
        filesTickets = door.map { DoorTickets($0) }
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        stage = FilesStage(
            host: self, look: look, mono: mono, titles: titles, defaults: self.defaults, home: home, dividing: "the tree and the file",
            behind: ThreadWords.showFiles
        )
        stage.stand(in: self)
        addSubview(toasts)
        toasts.onAction = { [weak self] id in
            guard let self else { return }
            DropToast.act(id, in: stage.drops, showInFinder: showInFinder)
        }
        toasts.onClose = { [weak self] in self?.stage.drops?.close($0) }
        toasts.onLeft = { [weak self] in self?.stage.drops?.close($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            stage.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsLayout = true
        }
    }

    /// Whether Files show: the tree, or a file over it.
    private(set) var filesShown = false

    var panel: FilesPanel? {
        stage.panel
    }

    var pane: FilePane? {
        stage.pane
    }

    /// The open file, while the keys are in it or were last in it with nothing holding them since.
    var filePaneHoldingKeys: FilePane? {
        stage.paneHoldingKeys
    }

    /// Files shown: the panel of the bench's workspace made and opened the first time, the keys given to its tree; shown again
    /// after it was hidden; hidden while it shows, its connection kept.
    func toggleFiles(_: Any?) {
        filesShown.toggle()
        guard let panel else {
            let made = stage.makePanel(.runner(project: Self.project, name: Self.workspace))
            addSubview(toasts, positioned: .above, relativeTo: nil)
            made.open()
            needsLayout = true
            layoutSubtreeIfNeeded()
            window?.makeFirstResponder(made.list)
            return
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if filesShown { window?.makeFirstResponder(panel.list) }
    }

    /// The file put behind the tree, its text kept, the tree taking the keys, as a thread's Show Files does.
    func showTree() {
        guard let panel = stage.panel else { return }
        stage.paneInFront = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(panel.list)
    }

    func starts(_: String) -> Bool {
        true
    }

    func pasteTarget(beside _: FilesStage) -> (@MainActor (String) -> Void)? {
        pasted
    }

    func filesHeadChanged(in _: FilesStage) {
        headsChanged += 1
    }

    func filesFollowingChanged(in _: FilesStage) {}

    func filesRedraw(_: FilesStage) {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func filesSlid(in _: FilesStage) {
        needsLayout = true
    }

    /// The file closed: the tree takes the keys where it shows.
    func filesGaveUpKeys(in _: FilesStage) {
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard let list = stage.panel?.list, !list.isHiddenOrHasHiddenAncestor else { return }
        window?.makeFirstResponder(list)
    }

    func filesDismissed(in _: FilesStage) {
        dismissed += 1
    }

    func dropsChanged(in _: FilesStage) {
        toasts.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        toasts.show((stage.drops?.jobs ?? []).map { ToastStack.Item(id: $0.id, says: DropToast.says($0.said)) })
    }

    func drop(_: DropRequest, landedAs names: [FileName], in _: FilesStage) {
        landed.append(names)
    }

    /// What each toast shown says, oldest first: its lines as one.
    var toastsSaid: [String] {
        toasts.toasts.map { [$0.says.words, $0.says.detail, $0.counted].compactMap(\.self).joined(separator: " · ") }
    }

    /// What the newest toast says: a test of one toast at a time reads the only one there.
    var said: Toast.Says? {
        toasts.items.last?.says
    }

    /// The newest toast closed, as its × closes it.
    func closeToast() {
        toasts.items.last.map { stage.drops?.close($0.id) }
    }

    /// The newest toast's action, as its button acts.
    func actToast() {
        toasts.items.last.map { DropToast.act($0.id, in: stage.drops, showInFinder: showInFinder) }
    }

    /// The button titled `title` of the newest toast that shows one: its action, or Close.
    func toastButton(_ title: String) -> NSButton? {
        toasts.toasts.reversed().lazy.flatMap { [$0.action, $0.close] }.first { !$0.isHidden && $0.title == title }
    }

    /// Compare, as its button is pressed on the open file's line.
    func compareFile() -> Bool {
        guard let pane = stage.pane, let theirs = pane.theirs else { return false }
        stage.compare(pane, theirs: theirs, again: false)
        return true
    }

    /// The conflict sheet's actions, as its buttons are titled; none while no sheet is up.
    var sheetOffers: [String] {
        (window?.attachedSheet as? ConflictSheet)?.buttons.map(\.title) ?? []
    }

    /// Presses the conflict sheet's button titled `title`.
    func pressSheet(_ title: String) -> Bool {
        guard let button = (window?.attachedSheet as? ConflictSheet)?.buttons.first(where: { $0.title == title }) else { return false }
        Support.press(button)
        return true
    }

    /// The tree fills it; a file stands over it while in front, the tree hidden under it once its slide in ends; the toasts over
    /// all of it.
    override func layout() {
        super.layout()
        if toasts.frame != bounds { toasts.frame = bounds }
        guard let panel = stage.panel else { return }
        let pane = stage.pane, covered = pane != nil && stage.paneInFront && stage.slide == nil
        if panel.isHidden != (!filesShown || covered) { panel.isHidden = !filesShown || covered }
        if panel.frame != bounds { panel.frame = bounds }
        guard let pane else { return }
        pane.covering = true
        pane.onShowBehind = { [weak self] in self?.showTree() }
        if pane.isHidden != (!filesShown || !stage.paneInFront) { pane.isHidden = !filesShown || !stage.paneInFront }
        if pane.frame != bounds { pane.frame = bounds }
    }
}


/// What a person could see but not reach in a view, and where a list's top row went: the files suites' own reads of their views.
@MainActor
enum FilesReach {
    /// Why a click at `view`'s middle would miss it now, with no display pass: nil when it lands.
    static func missesAClick(_ view: NSView) -> String? {
        let name = (view as? NSButton)?.title ?? String(describing: type(of: view))
        guard let window = view.window, let frameView = window.contentView?.superview else { return "\(name) is in no window" }
        guard view.bounds.width >= 1, view.bounds.height >= 1 else { return "\(name) has no frame (\(view.frame))" }
        let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let hit = frameView.hitTest(middle)
        guard let hit, hit === view || hit.isDescendant(of: view) else { return "\(name)'s middle \(middle) hits \(hit.map { String(describing: type(of: $0)) } ?? "nothing")" }
        return nil
    }

    /// What in `root` a person could see but not reach. A text field's own insides (the field
    /// editor's clip and viewport) are AppKit's, and overhang by design; rows scrolled out of view
    /// are judged only where they show.
    static func outOfReach(in root: NSView) -> [String] {
        root.layoutSubtreeIfNeeded()
        guard let window = root.window, let content = window.contentView, let frameView = content.superview else { return ["no window"] }
        var faults: [String] = []
        var leaves: [(view: NSView, rect: NSRect)] = []
        /// Where `view` shows in `root`: its alignment rect, cut by every scroll view's clip above it.
        func shown(_ view: NSView) -> NSRect {
            guard let parent = view.superview else { return .zero }
            var rect = root.convert(view.alignmentRect(forFrame: view.frame), from: parent)
            var above: NSView? = parent
            while let ancestor = above, ancestor !== root {
                if ancestor is NSClipView { rect = rect.intersection(root.convert(ancestor.bounds, from: ancestor)) }
                above = ancestor.superview
            }
            return rect
        }
        func named(_ view: NSView) -> String {
            let words = (view as? NSTextField)?.stringValue ?? (view as? NSButton)?.title ?? ""
            return words.isEmpty ? String(describing: type(of: view)) : "\"\(words.prefix(24))\""
        }
        func walk(_ view: NSView) {
            for child in view.subviews where !child.isHidden {
                let place = shown(child)
                let words = (child as? NSTextField)?.stringValue ?? (child as? NSButton)?.title ?? ""
                if child.frame.width < 1 || child.frame.height < 1 {
                    if !words.isEmpty { faults.append("\(named(child)) squeezed to nothing") }
                    continue
                }
                let inset = child is NSTextField ? 2.0 : 0
                let drawn = child.alignmentRect(forFrame: child.frame).insetBy(dx: inset, dy: 0)
                if !(view is NSClipView), !view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(drawn) {
                    faults.append("\(named(child)) at \(drawn) outside its \(type(of: view)) \(view.bounds)")
                }
                if let label = child as? NSTextField, !words.isEmpty, label.maximumNumberOfLines != 1, label.lineBreakMode == .byWordWrapping || label.lineBreakMode == .byCharWrapping,
                   let cell = label.cell, Double(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width, height: .greatestFiniteMagnitude)).height) > Double(label.frame.height) + 1
                {
                    faults.append("\(named(label)) clipped: its words need more than its \(label.frame.height) pt")
                }
                let drawnThings: Set = ["Initial", "Spinner", "Tile", "ProgressLine", "MenuRow", "Segments<Appearance>"]
                if !place.isEmpty, child is NSButton || drawnThings.contains(String(describing: type(of: child))) || (child is NSTextField && !words.isEmpty) {
                    leaves.append((child, place))
                }
                if let scroller = child as? QuietScroller, scroller.knobProportion < 1, scroller.thumb.height > 0 {
                    leaves.append((scroller, root.convert(scroller.thumb, from: scroller)))
                }
                if let label = child as? NSTextField, !label.isEditable, label.maximumNumberOfLines == 1, !words.isEmpty,
                   Double(label.intrinsicContentSize.width) > Double(label.frame.width) + 0.5
                {
                    let style = label.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
                    if ![NSLineBreakMode.byTruncatingTail, .byTruncatingMiddle, .byTruncatingHead].contains(style?.lineBreakMode) {
                        faults.append("\(named(label)) is cut with no ellipsis")
                    }
                }
                if let button = child as? NSButton, !place.isEmpty {
                    let face = button.alignmentRect(forFrame: button.bounds).insetBy(dx: 2, dy: 2)
                    if place.insetBy(dx: -0.5, dy: -0.5).contains(root.convert(face, from: button)) {
                        for point in [NSPoint(x: face.midX, y: face.midY), NSPoint(x: face.minX, y: face.midY), NSPoint(x: face.maxX, y: face.midY), NSPoint(x: face.midX, y: face.minY), NSPoint(x: face.midX, y: face.maxY)] {
                            let hit = content.hitTest(frameView.convert(button.convert(point, to: nil), from: nil))
                            if hit !== button, hit?.isDescendant(of: button) != true {
                                faults.append("\(named(button)) at \(point) reaches \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
                            }
                        }
                    }
                }
                if !(child is NSTextField) { walk(child) }
            }
        }
        walk(root)
        for (index, one) in leaves.enumerated() {
            for other in leaves.dropFirst(index + 1) where !one.view.isDescendant(of: other.view) && !other.view.isDescendant(of: one.view) {
                let both = one.rect.intersection(other.rect)
                if both.width > 1, both.height > 1 { faults.append("\(named(one.view)) and \(named(other.view)) overlap at \(both)") }
            }
        }
        return faults
    }

    /// `list` scrolled `down` pt, then `arrive`: the row that was at its top, and how far it moved from
    /// there; 0, it stayed. A list held at its old offset instead moves it by the rows that came.
    static func topMoved(_ list: SailList, down: Double, _ arrive: () throws -> Void) throws -> (id: String, by: Double) {
        let scroll = try #require(list.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: down))
        scroll.reflectScrolledClipView(scroll.contentView)
        list.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(abs(Double(list.visibleRect.minY) - down) < 0.5, "the list did not scroll \(down) pt down: \(list.visibleRect.minY)")
        let row = list.row(at: NSPoint(x: 1, y: list.visibleRect.minY)), id = try #require(SailList.id(list.entries[row]))
        let into = Double(list.visibleRect.minY - list.rect(ofRow: row).minY)
        try arrive()
        list.window?.contentView?.layoutSubtreeIfNeeded()
        let now = try #require(list.entries.firstIndex { SailList.id($0) == id }, "\(id) went")
        return (id, Double(list.visibleRect.minY - list.rect(ofRow: now).minY) - into)
    }

}
