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
    }

    public var isOpen: Bool {
        floating.isOpen
    }

    /// Its box on screen.
    public var frame: NSRect {
        floating.frame
    }

    /// The row the keys or the pointer highlight.
    public var highlighted: String? {
        state.keys.highlighted
    }

    /// Opens it over `window` against `trigger`, in its content's points with y down.
    public func open(in window: NSWindow, anchor: NSView?, trigger: CGRect, _ kind: MenuPlacement.Trigger) {
        self.window = window
        floating.open(in: window, anchor: anchor, trigger: trigger, kind, byKeys: state.keys.highlighted != nil)
    }

    public func close() {
        child?.close()
        floating.close()
    }

    private func closed() {
        resting?.cancel()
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

    /// `rect` on screen in `window`'s content, y down.
    public static func local(_ rect: NSRect, in window: NSWindow) -> CGRect {
        guard let content = window.contentView else { return .zero }
        let inContent = content.convert(window.convertFromScreen(rect), from: nil)
        return CGRect(x: Double(inContent.minX), y: Double(content.bounds.height) - Double(inContent.maxY), width: Double(inContent.width), height: Double(inContent.height))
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

    final class Coordinator {
        var menu: MenuPresenter?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context _: Context) -> PassThroughView {
        PassThroughView()
    }

    static func dismantleNSView(_: PassThroughView, coordinator: Coordinator) {
        coordinator.menu?.close()
    }

    func updateNSView(_ view: PassThroughView, context: Context) {
        let open = context.coordinator.menu?.isOpen == true
        if isPresented, !open, let window = view.window {
            let byKeys = NSApp.currentEvent?.type == .keyDown || kind == .popUp
            let menu = MenuPresenter(items, head: head, look: Look.of(view.effectiveAppearance), byKeys: byKeys, choose: choose)
            menu.onClose = { [binding = $isPresented] in binding.wrappedValue = false }
            context.coordinator.menu = menu
            menu.open(in: window, anchor: view, trigger: MenuPresenter.local(window.convertToScreen(view.convert(view.bounds, to: nil)), in: window), kind)
        } else if !isPresented, open {
            context.coordinator.menu?.close()
        }
    }
}

/// What a right-click menu hangs from: a view behind its owner that no click reaches, watching for a right-click inside it.
private struct ContextAnchor: NSViewRepresentable {
    let items: [MenuItem]
    let choose: (String) -> Void

    func makeNSView(context _: Context) -> ContextWatch {
        ContextWatch()
    }

    func updateNSView(_ view: ContextWatch, context _: Context) {
        view.items = items
        view.choose = choose
    }
}

/// A view no click reaches.
class PassThroughView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

/// Opens its menu at a right-click inside its frame, which goes no further.
final class ContextWatch: PassThroughView {
    var items: [MenuItem] = []
    var choose: (String) -> Void = { _ in }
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
        guard !items.isEmpty, let window, event.window === window, !isHiddenOrHasHiddenAncestor, bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
        let menu = MenuPresenter(items, look: Look.of(effectiveAppearance), byKeys: false, choose: choose)
        presenter = menu
        let point = MenuPresenter.local(window.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)), in: window)
        menu.open(in: window, anchor: nil, trigger: point, .pointer)
        return true
    }

    isolated deinit {
        if let watch { NSEvent.removeMonitor(watch) }
    }
}
