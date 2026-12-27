import SailDesign
import SwiftUI
import UIKit

/// The phone's one toast (DESIGN-SYSTEM.md, Toast, on the phone): an ink capsule above the composer or the tab bar, saying what was
/// done in a few words, with at most one action in strong words (no icon), Undo the usual one. One at a time: a new one replaces the
/// one shown. It stays about ``lasts`` and goes by itself, but not while VoiceOver's focus is on it; VoiceOver hears it as it comes.
/// It eases in, rising a little, and fades out; under Reduce Motion it only fades.
///
/// The rule for using it: only for an action whose result is off screen (a file deleted from a page that then goes, a thread marked
/// done whose page shows nothing else) or that can be undone. Never for an error: a refusal is said in place, in the server's words,
/// where the person acted. Never for what the screen already shows changing. One narrow exception: a toast's own Undo that the server
/// refused is said by the toast that replaces it, in the server's words ("Couldn't restore plan.md. <words>"), as nowhere else on
/// screen is left to say it.
///
/// The shell holds one and hosts it once (``ToastStage``); any screen posts through the environment (``EnvironmentValues/toasts``).
@MainActor
@Observable
public final class Toasts {
    /// A toast: its words, and its one action's words where it has one.
    public struct Toast: Identifiable, Equatable {
        public let id: Int
        public let words: String
        public let action: String?
        let perform: (() -> Void)?

        nonisolated public static func == (one: Toast, other: Toast) -> Bool {
            one.id == other.id && one.words == other.words && one.action == other.action
        }
    }

    /// How long a toast stays when nothing holds it.
    public static let lasts = Duration.seconds(4)

    /// The toast shown; nil while none is.
    public private(set) var shown: Toast?
    /// The top edges, in the window, of what stands at the screen's foot (the composer, the tab bar) on the screens in sight, by who
    /// told them: the toast stands above the highest.
    private(set) var floors: [String: Double] = [:]
    @ObservationIgnored private var made = 0
    @ObservationIgnored private var held = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let wait: @MainActor (Duration) async -> Void
    @ObservationIgnored private let announce: @MainActor (String) -> Void

    /// `wait` sleeps for a toast's stay (a test's waits on its own word); `announce` tells VoiceOver.
    public init(
        wait: @escaping @MainActor (Duration) async -> Void = { duration in try? await Task.sleep(for: duration) },
        announce: @escaping @MainActor (String) -> Void = { words in AccessibilityNotification.Announcement(words).post() }
    ) {
        self.wait = wait
        self.announce = announce
    }

    /// Shows `words`, with `action` that `perform` does where there is one, in place of any toast shown.
    public func show(_ words: String, action: String? = nil, perform: (() -> Void)? = nil) {
        made += 1
        let toast = Toast(id: made, words: words, action: perform == nil ? nil : action, perform: perform)
        shown = toast
        held = false
        announce(toast.action.map { "\(words), \($0)" } ?? words)
        time(toast.id)
    }

    /// The action of toast `id`, done once, where it is still the one shown (a tap on one fading out never does the action of the one
    /// that replaced it); the toast goes.
    public func act(_ id: Int) {
        guard let toast = shown, toast.id == id else { return }
        dismiss()
        toast.perform?()
    }

    /// The toast goes now, and with it any hold of VoiceOver's: a sign-out or a change of company calls this, so no toast acts on a
    /// session that is gone.
    public func dismiss() {
        timer?.cancel()
        timer = nil
        held = false
        shown = nil
    }

    /// VoiceOver's focus came onto the toast, or left it: while it is there the toast stays; once it leaves, the toast's stay starts
    /// again.
    func hold(_ focused: Bool) {
        guard let id = shown?.id, focused != held else { return }
        held = focused
        if focused {
            timer?.cancel()
            timer = nil
        } else {
            time(id)
        }
    }

    /// The top edge of what stands at the foot of a screen in sight, by `id`; nil once it is gone.
    func floor(_ id: String, at top: Double?) {
        if floors[id] != top { floors[id] = top }
    }

    private func time(_ id: Int) {
        timer?.cancel()
        timer = Task { [weak self, wait] in
            await wait(Self.lasts)
            guard !Task.isCancelled, let self, self.shown?.id == id, !self.held else { return }
            self.dismiss()
        }
    }
}

public extension EnvironmentValues {
    /// The shell's toasts, which a screen posts to; nil where a screen is shown alone (a preview, a test).
    @Entry var toasts: Toasts?
}

public extension View {
    /// Marks this view as what stands at the foot of its screen (the composer, a tab root's bottom edge): while it is in sight, a toast
    /// stands above its top edge.
    func toastFloor() -> some View {
        modifier(ToastFloor())
    }

    /// Hosts `toasts` over this view, once, at the shell: the toast above the highest floor in sight, else above the home indicator.
    func toastStage(_ toasts: Toasts) -> some View {
        overlay { ToastStage(toasts: toasts) }.environment(\.toasts, toasts)
    }
}

private struct ToastFloor: ViewModifier {
    @Environment(\.toasts) private var toasts
    @State private var id = UUID().uuidString
    @State private var top: Double?
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Double.self) { proxy in Double(proxy.frame(in: .global).minY) } action: { now in
                top = now
                if shown { toasts?.floor(id, at: now) }
            }
            .onAppear {
                shown = true
                toasts?.floor(id, at: top)
            }
            .onDisappear {
                shown = false
                toasts?.floor(id, at: nil)
            }
    }
}

/// The measures of the phone's toast: its capsule's height and insets, the gap between its words and its action, and its room above
/// what it stands on.
enum ToastMeasure {
    static let height = Look.Size.bar
    static let inset = Look.Space.xl, gap = Look.Space.xl
    static let above = Look.Space.m
    static let side = Look.Space.l
}

/// Where the shown toast stands: over everything, centred, above the highest floor in sight (or the home indicator where none is),
/// easing in and out as it comes and goes.
struct ToastStage: View {
    let toasts: Toasts
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { room in
            let window = room.frame(in: .global)
            let floor = toasts.floors.values.min().map { $0 - window.minY } ?? Double(room.size.height)
            ZStack(alignment: .bottom) {
                Color.clear
                if let toast = toasts.shown {
                    ToastView(toast: toast, act: { toasts.act(toast.id) }, hold: toasts.hold)
                        .id(toast.id)
                        .padding(.horizontal, ToastMeasure.side)
                        .padding(.bottom, max(Double(room.size.height) - floor, 0) + ToastMeasure.above)
                        .transition(reduced ? .opacity : .asymmetric(
                            insertion: .opacity.combined(with: .offset(y: Look.Ease.toastRise)).animation(.easeOut(duration: Look.Timing.toastIn)),
                            removal: .opacity.animation(.linear(duration: Look.Timing.toastOut))
                        ))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduced ? .linear(duration: Look.Timing.toastOut) : .easeOut(duration: Look.Timing.toastIn), value: toasts.shown?.id)
        }
        .allowsHitTesting(toasts.shown != nil)
    }
}

/// A toast as it is drawn: an ink capsule (the phone card's corner, which rounds one line's height to a capsule's ends and keeps its corners where the words take two),
/// its words in the label style on ink, its one action in strong words beside them.
struct ToastView: View {
    let toast: Toasts.Toast
    let act: () -> Void
    let hold: (Bool) -> Void
    @Environment(\.look) private var look
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        HStack(spacing: ToastMeasure.gap) {
            Text(toast.words)
                .sailText(.label)
                .lineLimit(2)
                .padding(.vertical, Look.Space.s)
            if let action = toast.action {
                Button(action: act) {
                    Text(action)
                        .sailText(.labelStrong)
                        .frame(minHeight: ToastMeasure.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("toast-action")
            }
        }
        .foregroundStyle(Color(look.onInverse))
        .padding(.horizontal, ToastMeasure.inset)
        .frame(minHeight: ToastMeasure.height)
        .background(Color(look.inverse), in: RoundedRectangle(cornerRadius: Look.Corner.touchCard, style: .continuous))
        .sailDepth(.floating)
        .accessibilityElement(children: .contain)
        .accessibilityFocused($focused)
        .onChange(of: focused) { _, now in hold(now) }
        .accessibilityIdentifier("toast")
    }
}
