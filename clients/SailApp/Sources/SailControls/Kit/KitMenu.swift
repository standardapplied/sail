import AppKit
import SailLook
import SwiftUI

/// A kit menu shown over a window, and its submenus (DESIGN-SYSTEM.md section 5, Menu): its rows in a ``Floating`` box placed against
/// its trigger, its keys held while it shows. A choice closes every level and is told to `choose`; Escape and ← close one level; a
/// submenu opens beside its row after the pointer rests `Look.Timing.submenuDelay` on it, or at once by → or Return. An AppKit view
/// opens one as a SwiftUI view does.
@MainActor
public final class MenuPresenter {
    private let state: MenuState
    private let floating: Floating
    private let keysView = MenuKeysView()
    private let choose: (String) -> Void
    private var child: MenuPresenter?
    private weak var window: NSWindow?
    private var resting: Task<Void, Never>?
    private let isSubmenu: Bool
    public var onClose: () -> Void = {}
    /// Told when the pointer comes to rest in it: a submenu tells its parent, which then keeps it open.
    var entered: () -> Void = {}

    /// `head`, where given, stands over the rows above a separator: who is signed in, a setting's value.
    public convenience init(_ items: [MenuItem], head: AnyView? = nil, look: Look, byKeys: Bool, choose: @escaping (String) -> Void) {
        self.init(items, head: head, look: look, byKeys: byKeys, isSubmenu: false, choose: choose)
    }

    private init(_ items: [MenuItem], head: AnyView? = nil, look: Look, byKeys: Bool, isSubmenu: Bool, choose: @escaping (String) -> Void) {
        self.isSubmenu = isSubmenu
        state = MenuState(items, byKeys: byKeys)
        self.choose = choose
        floating = Floating(MenuBox(state: state, head: head), keys: keysView, look: look)
        keysView.press = { [weak self] key in self?.press(key) }
        state.effect = { [weak self] effect in self?.act(effect) }
        state.rested = { [weak self] choice in self?.rest(on: choice) }
        floating.onClose = { [weak self] in self?.closed() }
        floating.onGoing = { [weak self] in self?.onGoing() }
    }

    public var isOpen: Bool {
        floating.isOpen
    }

    /// Shown and not going: a menu fading out is already put away to what opened it.
    public var isShowing: Bool {
        floating.isShowing
    }

    /// Told as it starts going, its fade out begun: what opened it may open it again at once.
    public var onGoing: () -> Void = {}

    /// Its box on screen.
    public var frame: NSRect {
        floating.frame
    }

    /// The row the keys or the pointer highlight.
    public var highlighted: String? {
        state.keys.highlighted
    }

    /// The top-level menu open now, as an assistive app or the drive reads it; nil while none is.
    public private(set) static weak var shown: MenuPresenter?

    /// Its rows' items, as it lists them.
    public var items: [MenuItem] {
        state.keys.items
    }

    /// Its box against what it opened from: where it stands in its window's content, with y down.
    public var placed: CGRect? {
        window.map { Self.local(floating.frame, in: $0) }
    }

    /// The row `id` chosen as a click on it chooses it: every level closed, then the choice told; nothing for a row that is off or
    /// not there.
    public func pick(_ id: String) {
        guard items.contains(where: { $0.choice?.id == id && $0.choice?.enabled == true }) else { return }
        close()
        choose(id)
    }

    /// Opens it over `window` against `trigger`, in its content's points with y down.
    public func open(in window: NSWindow, anchor: NSView?, trigger: CGRect, _ kind: MenuPlacement.Trigger) {
        self.window = window
        if !isSubmenu { Self.shown = self }
        floating.open(in: window, anchor: anchor, trigger: trigger, kind, byKeys: state.keys.highlighted != nil)
    }

    public func close() {
        child?.close()
        floating.close()
    }

    private func closed() {
        resting?.cancel()
        if Self.shown === self { Self.shown = nil }
        onClose()
    }

    private func press(_ key: MenuKeys.Key) {
        if let child, child.isOpen { return child.press(key) }
        state.press(key)
    }

    private func act(_ effect: MenuKeys.Effect) {
        switch effect {
        case .none: break
        case .close: close()
        case .closeSubmenu: if isSubmenu { floating.close() }
        case let .choose(choice):
            close()
            choose(choice.id)
        case let .openSubmenu(choice): openSubmenu(choice, byKeys: true)
        }
    }

    /// The pointer rests on a row with a submenu: it opens after the submenu's delay unless the pointer moves on.
    /// The pointer rests on `choice`'s row: after the submenu's delay its submenu opens, or the one open closes. Waiting before
    /// closing is the safe way to the submenu: the pointer crossing a sibling row on its way there leaves it open, as it enters it
    /// first.
    private func rest(on choice: MenuChoice) {
        entered()
        resting?.cancel()
        guard choice.submenu != nil || child?.isOpen == true, state.opened != choice.id else { return }
        resting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Look.Timing.submenuDelay))
            guard !Task.isCancelled, let self else { return }
            if choice.submenu == nil { self.child?.close() } else { self.openSubmenu(choice, byKeys: false) }
        }
    }

    /// Row `id`'s submenu opened, as → opens it on that row.
    package func openSubmenu(of id: String) {
        guard let choice = items.compactMap(\.choice).first(where: { $0.id == id && $0.submenu != nil }) else { return }
        openSubmenu(choice, byKeys: true)
    }

    /// The submenu open over it, where one is.
    package var submenu: MenuPresenter? {
        child?.isOpen == true ? child : nil
    }

    private func openSubmenu(_ choice: MenuChoice, byKeys: Bool) {
        guard let items = choice.submenu, let window, let content = window.contentView, state.opened != choice.id else { return }
        child?.close()
        let sub = MenuPresenter(items, look: Look.of(content.effectiveAppearance), byKeys: byKeys, isSubmenu: true) { [weak self] id in
            self?.close()
            self?.choose(id)
        }
        sub.onClose = { [weak self, weak sub] in
            guard let self, self.child === sub else { return }
            self.child = nil
            self.state.opened = nil
            self.window?.makeFirstResponder(self.keysView)
        }
        sub.entered = { [weak self] in self?.resting?.cancel() }
        child = sub
        state.opened = choice.id
        let box = Self.local(floating.frame, in: window)
        let row = CGRect(x: box.minX, y: box.minY + MenuMeasure.padding + offset(of: choice.id), width: box.width, height: MenuMeasure.row)
        sub.open(in: window, anchor: floating.popover.box, trigger: row, .submenu(parent: box))
    }

    /// How far down its box's rows `id`'s row starts.
    private func offset(of id: String) -> Double {
        var top = headHeight
        for item in state.keys.items {
            if item.choice?.id == id { return top }
            top += MenuMeasure.height([item]) - 2 * MenuMeasure.padding
        }
        return top
    }

    /// What stands over the rows: the head and its separator, the filter and its.
    private var headHeight: Double {
        guard let box = floating.popover.box.inside.subviews.first else { return 0 }
        return Double(box.fittingSize.height) - (MenuMeasure.height(state.keys.items) - 2 * MenuMeasure.padding)
    }

    /// `rect` in `content`'s own points turned to y down, or back: the same flip both ways, none where `content` is flipped already
    /// (a SwiftUI shell's hosting view is; a plain view is not).
    public static func downward(_ rect: NSRect, in content: NSView) -> CGRect {
        guard !content.isFlipped else { return rect }
        return CGRect(x: Double(rect.minX), y: Double(content.bounds.height) - Double(rect.maxY), width: Double(rect.width), height: Double(rect.height))
    }

    /// `rect` on screen in `window`'s content, y down.
    public static func local(_ rect: NSRect, in window: NSWindow) -> CGRect {
        guard let content = window.contentView else { return .zero }
        return downward(content.convert(window.convertFromScreen(rect), from: nil), in: content)
    }
}

public extension View {
    /// The kit's menu opened from this view while `isPresented` (DESIGN-SYSTEM.md section 5, Menu): `items`, placed as `from` rules,
    /// its choice told to `choose`; `isPresented` goes false as it closes. Give the trigger `on: isPresented` while it shows.
    func kitMenu(isPresented: Binding<Bool>, from kind: MenuPlacement.Trigger, items: [MenuItem], choose: @escaping (String) -> Void) -> some View {
        modifier(Anchored(anchor: MenuAnchor(isPresented: isPresented, kind: kind, items: items, head: nil, choose: choose)))
    }

    /// ``kitMenu(isPresented:from:items:choose:)`` with `head` over its rows.
    func kitMenu(isPresented: Binding<Bool>, from kind: MenuPlacement.Trigger, items: [MenuItem], head: some View, choose: @escaping (String) -> Void) -> some View {
        modifier(Anchored(anchor: MenuAnchor(isPresented: isPresented, kind: kind, items: items, head: AnyView(head), choose: choose)))
    }

    /// The kit's menu as this view's right-click menu: `items` open with their top-leading corner at the pointer; nothing where
    /// there are none. The system's context menu is never used.
    func kitContextMenu(_ items: [MenuItem], choose: @escaping (String) -> Void) -> some View {
        modifier(Anchored(anchor: ContextAnchor(items: items, choose: choose)))
    }
}

/// A view with an AppKit anchor behind it; drawn offscreen, where no AppKit view stands, the view alone.
private struct Anchored<Anchor: View>: ViewModifier {
    let anchor: Anchor
    @Environment(\.drawsOffscreen) private var offscreen

    func body(content: Content) -> some View {
        if offscreen { content } else { content.background(anchor) }
    }
}

/// What a SwiftUI trigger's menu hangs from: a view behind it that no click reaches, whose frame is the trigger's.
private struct MenuAnchor: NSViewRepresentable {
    @Binding var isPresented: Bool
    let kind: MenuPlacement.Trigger
    let items: [MenuItem]
    let head: AnyView?
    let choose: (String) -> Void
    /// Read here, not from the context, so that its trigger going out of reach updates the anchor.
    @Environment(\.isEnabled) private var enabled

    final class Coordinator {
        var menu: MenuPresenter?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context _: Context) -> WindowedView {
        WindowedView()
    }

    static func dismantleNSView(_: WindowedView, coordinator: Coordinator) {
        coordinator.menu?.close()
    }

    /// Asked to show before its trigger is in a window and laid (a row's ⋯ that appears with its menu asked open), it opens once it
    /// is. Its trigger put out of reach (a side panel set aside, which stays laid out of sight) closes it, as leaving its window
    /// does, once this update is over: the close tells `isPresented`.
    func updateNSView(_ view: WindowedView, context: Context) {
        let open = context.coordinator.menu?.isShowing == true
        view.leaving = { [coordinator = context.coordinator] in coordinator.menu?.close() }
        view.inWindow = nil
        if !enabled {
            if open { DispatchQueue.main.async { [coordinator = context.coordinator] in coordinator.menu?.close() } }
        } else if isPresented, !open, view.window == nil || view.bounds.isEmpty {
            view.inWindow = { [weak view] in if let view { present(from: view, context.coordinator) } }
        } else if isPresented, !open {
            present(from: view, context.coordinator)
        } else if !isPresented, open {
            context.coordinator.menu?.close()
        }
    }

    private func present(from view: NSView, _ coordinator: Coordinator) {
        guard isPresented, let window = view.window, coordinator.menu?.isShowing != true else { return }
        let byKeys = NSApp.currentEvent?.type == .keyDown || kind == .popUp
        let menu = MenuPresenter(items, head: head, look: Look.of(view.effectiveAppearance), byKeys: byKeys, choose: choose)
        // Put away to its trigger as it starts going, not at its fade's end: a press on the trigger meanwhile opens it again rather
        // than toggling a choice still standing off. Only the trigger's latest menu tells it, not one still fading out behind it.
        let putAway = { [binding = $isPresented, weak coordinator, weak menu] in
            if let menu, coordinator?.menu === menu { binding.wrappedValue = false }
        }
        menu.onGoing = putAway
        menu.onClose = putAway
        coordinator.menu = menu
        view.layoutSubtreeIfNeeded()
        menu.open(in: window, anchor: view, trigger: MenuPresenter.local(window.convertToScreen(view.convert(view.bounds, to: nil)), in: window), kind)
    }
}

/// A view no click reaches that tells, once, that it stands in a window with its frame laid: where a menu hangs from it; and
/// that it left its window or was hidden, as its trigger did, when the menu hanging from it goes.
final class WindowedView: PassThroughView {
    var inWindow: (() -> Void)?
    var leaving: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { leaving?() }
        tellOnceLaid()
    }

    override func viewDidHide() {
        super.viewDidHide()
        leaving?()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        tellOnceLaid()
    }

    private func tellOnceLaid() {
        guard window != nil, !bounds.isEmpty, let told = inWindow else { return }
        inWindow = nil
        DispatchQueue.main.async(execute: told)
    }
}

/// What a right-click menu hangs from: a view behind its owner that no click reaches, watching for a right-click on its owner.
private struct ContextAnchor: NSViewRepresentable {
    let items: [MenuItem]
    let choose: (String) -> Void
    /// Read here, not from the context, so that its owner going out of reach updates the watch.
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context _: Context) -> ContextWatch {
        ContextWatch()
    }

    func updateNSView(_ view: ContextWatch, context _: Context) {
        view.items = items
        view.choose = choose
        view.reached = enabled
    }
}

/// A view no click reaches.
class PassThroughView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

/// Opens its menu at a right-click on its owner, which goes no further: no sheet over its window, inside its frame, its owner in
/// reach (not disabled) and drawn (nothing it stands in made transparent), as a side panel set aside is neither, and nothing else
/// in front at that point, the window's own hit test landing on the SwiftUI content it stands in, not on a view over it (a
/// terminal over a side panel laid out of sight). Its owner put out of reach closes the menu it opened.
final class ContextWatch: PassThroughView {
    var items: [MenuItem] = []
    var choose: (String) -> Void = { _ in }
    var reached = true {
        didSet { if !reached { presenter?.close() } }
    }

    private var watch: Any?
    private var presenter: MenuPresenter?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let watch { NSEvent.removeMonitor(watch) }
        watch = nil
        guard window != nil else { return }
        watch = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.open(at: event) ?? false }
            return taken ? nil : event
        }
    }

    private func open(at event: NSEvent) -> Bool {
        guard !items.isEmpty, reached, let window, event.window === window, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor, drawn,
              bounds.contains(convert(event.locationInWindow, from: nil)),
              let front = window.contentView?.superview?.hitTest(event.locationInWindow), isDescendant(of: front) else { return false }
        let menu = MenuPresenter(items, look: Look.of(effectiveAppearance), byKeys: false, choose: choose)
        presenter = menu
        let point = MenuPresenter.local(window.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)), in: window)
        menu.open(in: window, anchor: nil, trigger: point, .pointer)
        return true
    }

    /// Nothing it stands in is made transparent.
    private var drawn: Bool {
        sequence(first: self as NSView, next: \.superview).allSatisfy { $0.alphaValue > 0 }
    }

    isolated deinit {
        if let watch { NSEvent.removeMonitor(watch) }
    }
}
