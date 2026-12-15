import AppKit
import SailAPI
import SailLook

/// The open thread's controls, at the trailing end of its header row (``ThreadHeader``, DESIGN-SYSTEM.md section 4), quiet small
/// icon buttons: its owner's Files and Terminal, each opening or closing its drawer (``onOpen``), drawn held and said to VoiceOver as
/// on while its drawer shows (``shown``), both off with why while Sail does not ask the server (``off``) but one that shows, which
/// closes, on whatever the thread's computer; and, for a thread read, ⋯, whose menu, hung from its trailing corner as it stands at
/// the header's end, is what the person may do with the thread's task (``TaskOffer``) and then, its owner, with its computer
/// (``ComputerItem``), a group of its own; ⋯ is off while that is nothing, and in flight, a spinner in place of its dots and no menu,
/// while a write of the task is under way. The header lays them (``buttons``).
@MainActor
public final class ThreadActions: NSObject {
    public let files: SailButton
    public let terminal: SailButton
    public let more: SailButton

    public var look: Look {
        didSet {
            for button in [files, terminal, more] {
                button.look = look
            }
            showMore()
        }
    }

    /// The drawers the person is offered, their owner's Files and Terminal; none for anyone else.
    public var drawers: [ThreadPart] = [] {
        didSet { if drawers != oldValue { showOpeners() } }
    }

    /// Why Files and Terminal cannot be opened now: Sail not connected; nil, they can, whatever the thread's computer, whose state
    /// their drawer says.
    public var off: ThreadPartsOff? {
        didSet { if off != oldValue { showOpeners() } }
    }

    /// The drawers that show, whose buttons are drawn held.
    public var shown: Set<ThreadPart> = [] {
        didSet { if shown != oldValue { showOpeners() } }
    }

    /// The thread's task as ⋯ offers it; nil, a thread not yet read: no ⋯.
    public var task: ThreadTask? {
        didSet { if task != oldValue { showMore() } }
    }

    /// What its owner may do with the thread's computer from ⋯; none for anyone else.
    public var computer: [ComputerItem] = [] {
        didSet { if computer != oldValue { showMore() } }
    }

    /// The person pressed Files or Terminal: the drawer to open, or to close where it shows.
    public var onOpen: @MainActor (ThreadPart) -> Void = { _ in }
    /// What the person chose of ⋯'s task items.
    public var onTask: @MainActor (TaskOffer) -> Void = { _ in }
    /// What the thread's owner chose of ⋯'s computer items.
    public var onComputer: @MainActor (ComputerOffer) -> Void = { _ in }

    public init(look: Look, mono: LabelFont) {
        self.look = look
        func opener(_ part: ThreadPart) -> SailButton {
            SailButton(icon: part.icon ?? .more, label: part.said, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)
        }
        files = opener(.files)
        terminal = opener(.terminal)
        more = SailButton(icon: .more, label: ThreadWords.more, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)
        super.init()
        for (part, button) in openers {
            button.target = self
            button.action = #selector(opened(_:))
            button.setAccessibilitySubrole(.toggle)
            if let keys = part.keys { button.says(menuKey: keys.said, mono: mono) }
        }
        more.target = self
        more.action = #selector(openMore(_:))
        showOpeners()
        showMore()
    }

    private var openers: [(part: ThreadPart, button: SailButton)] {
        [(.files, files), (.terminal, terminal)]
    }

    /// The buttons the header shows, in order: Files and Terminal where the person is offered them, then ⋯ for a thread read.
    public var buttons: [SailButton] {
        openers.filter { drawers.contains($0.part) }.map(\.button) + (task == nil ? [] : [more])
    }

    /// Files and Terminal as the connection and the drawers stand: on with their key on hover while they can be opened, else off
    /// with why, but one that shows, which closes; one that shows held, and said to VoiceOver as on.
    private func showOpeners() {
        for (part, button) in openers {
            let open = shown.contains(part)
            button.isHidden = !drawers.contains(part)
            button.isEnabled = off == nil || open
            button.why = button.isEnabled ? nil : off?.said(part)
            button.held = open
            button.setAccessibilityValue(open ? 1 : 0)
        }
    }

    /// ⋯ said again: shown for a thread read, off while it offers nothing, in flight with no menu while a write of the task is under
    /// way.
    private func showMore() {
        more.isHidden = task == nil
        more.menu = menu
        more.isEnabled = more.menu != nil
        if more.busyWord != task?.busy { more.fly(task?.busy) }
    }

    /// ⋯'s menu in the look: what the person may do with the task, then the computer's items, a group of their own; none while a
    /// write of the task is under way, or it offers nothing.
    private var menu: RowMenu? {
        guard let task, task.busy == nil, !task.offers.isEmpty || !computer.isEmpty else { return nil }
        let tasks = TaskOffer.actions(task.offers) { [weak self] in self?.onTask($0) }
        let computers = ComputerItem.actions(computer, after: !tasks.isEmpty) { [weak self] in self?.onComputer($0) }
        return RowMenu(tasks + computers, look: look)
    }

    @objc private func opened(_ sender: SailButton) {
        guard let part = openers.first(where: { $0.button === sender })?.part else { return }
        onOpen(part)
    }

    /// ⋯ pressed: its menu hung from its trailing corner, as a button at a row's end hangs one, so it never runs past the window.
    @objc private func openMore(_ sender: SailButton) {
        guard let menu = sender.menu else { return }
        MenuOpener.open(menu, fromTrailingCornerOf: sender)
    }
}

/// What a thread's owner may do with its computer from the thread (V8 rule 16): stop it while it runs; delete it while it is stopped,
/// once they have seen what Sail finds it would lose.
public enum ComputerOffer: CaseIterable, Equatable, Sendable {
    case stop, delete

    /// Its menu item's words.
    public var title: String {
        switch self {
        case .stop: ComputerWords.stop
        case .delete: ComputerWords.delete
        }
    }

    /// Its menu item's words, off, while it is under way.
    public var busy: String {
        switch self {
        case .stop: ComputerWords.stopping
        case .delete: ComputerWords.deleting
        }
    }
}

/// One of the computer's items on a thread's ⋯: what it offers, and whether it can be chosen now.
public struct ComputerItem: Equatable, Sendable {
    public let offer: ComputerOffer
    public let enabled: Bool

    public init(_ offer: ComputerOffer, enabled: Bool = true) {
        self.offer = offer
        self.enabled = enabled
    }

    /// Its words: what it does, or, off, that it is under way.
    public var title: String {
        enabled ? offer.title : offer.busy
    }

    /// What a thread's owner is offered for its computer: while a stop or delete of it is under way (`ending`), that one alone, off,
    /// saying so; else, while Sail may ask the server for it (`free`: it asks, the thread is read and no start of the computer is
    /// on its way), Stop while the computer runs and Delete while it is stopped; nothing while it has none, starts or failed.
    public static func offered(running: Bool, stopped: Bool, ending: ComputerOffer?, free: Bool) -> [ComputerItem] {
        if let ending { return [ComputerItem(ending, enabled: false)] }
        guard free else { return [] }
        return running ? [ComputerItem(.stop)] : stopped ? [ComputerItem(.delete)] : []
    }

    /// `items` as a menu's actions, a group of their own under a separator `after` the task's; Delete in the error's ink. Each runs
    /// `run` while it is on.
    public static func actions(_ items: [ComputerItem], after: Bool, run: @escaping @MainActor (ComputerOffer) -> Void) -> [SailList.Action] {
        items.enumerated().map { index, item in
            SailList.Action(item.title, onRow: false, startsGroup: after && index == 0, destructive: item.offer == .delete, enabled: { item.enabled }) { run(item.offer) }
        }
    }
}
