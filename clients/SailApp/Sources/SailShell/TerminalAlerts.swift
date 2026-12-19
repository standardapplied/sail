import AppKit
import Observation
import SailDesign
import SailTerminal
import SailVT
import UserNotifications

/// The sound a terminal that wants the person makes.
@MainActor
package protocol AttentionSound {
    func play()
}

/// A macOS notification that a terminal wants the person: the terminal, by the name its row is listed under, its title as its row
/// says it, and what it wants.
package struct AttentionNotice: Equatable, Sendable {
    package let terminal: String
    package let title: String
    package let body: String
}

/// The macOS notifications of terminals that want the person.
@MainActor
package protocol AttentionNotices: AnyObject {
    /// Posts `notice` in the place of any posted before for its terminal, asking the person's leave the first time; whether it
    /// was posted (false where they refused, or the system did).
    func post(_ notice: AttentionNotice) async -> Bool
    /// The notification posted for `terminal` taken back: it wants the person no longer.
    func withdraw(_ terminal: String)
}

/// The app's one hearing of what every terminal it holds asks of the person (DESIGN-SYSTEM.md section 6, Terminals), whatever shows
/// the terminal or parks it: this Mac's panes shown or hidden, a thread's Terminal drawer, a Cloud pane shown or parked
/// (``follow(_:as:)``). ``TerminalAttentions`` decides; this says it: the rows and the rail read it, a short system sound plays, and,
/// while the app is not in front, a macOS notification is posted, or the Dock icon bounces once where none is. A terminal shown to
/// the person (in sight, in the key window of the app in front, once the turn that showed it is over) wants them no longer; one that ended or was let go is forgotten. The
/// sound and the notifications are each a setting of this Mac's, on until turned off. Nothing is kept between launches.
@Observable
@MainActor
package final class TerminalAlerts {
    /// Where the two settings are kept on this Mac.
    package static let soundKey = "terminals.attention.sound", noticesKey = "terminals.attention.notices"

    /// Which terminals want the person, and why.
    package private(set) var attentions = TerminalAttentions()
    /// Play a sound when a terminal wants you.
    package var sounds: Bool {
        didSet { defaults.set(sounds, forKey: Self.soundKey) }
    }
    /// Notify when a terminal wants you.
    package var notifies: Bool {
        didSet { defaults.set(notifies, forKey: Self.noticesKey) }
    }

    /// The sound, and the notifications: none where the app cannot post one (a test, a drive, a build with no bundle).
    @ObservationIgnored package var sound: (any AttentionSound)? = SystemSound()
    @ObservationIgnored package var notices: (any AttentionNotices)?
    /// Whether the app is in front, and whether `window` is the one the person types in. A test, which orders none in, says.
    @ObservationIgnored package var active: @MainActor () -> Bool = { NSApp.isActive }
    @ObservationIgnored package var key: @MainActor (NSWindow?) -> Bool = { $0?.isKeyWindow == true }
    /// The Dock icon bounced once: what the app did for a bell before it posted notifications.
    @ObservationIgnored package var bounce: @MainActor () -> Void = { NSApp.requestUserAttention(.informationalRequest) }
    @ObservationIgnored package var now: @MainActor () -> ContinuousClock.Instant = { .now }
    /// A terminal's title as its row says it, by the name it is listed under; nil for one not listed.
    @ObservationIgnored package var title: @MainActor (String) -> String? = { _ in nil }
    /// Which terminals want the person changed.
    @ObservationIgnored package var onChange: @MainActor () -> Void = {}

    @ObservationIgnored private let defaults: UserDefaults
    /// The pane of each terminal that wants the person: looked at again (``look()``), it wants them no longer.
    @ObservationIgnored private var panes: [String: WeakPane] = [:]
    @ObservationIgnored private var watches: [any NSObjectProtocol] = []
    /// The notification being posted, which the next waits for.
    @ObservationIgnored private var posting: Task<Void, Never>?
    /// A look is due on the next turn (``lookSoon()``).
    @ObservationIgnored private var looking = false

    private struct WeakPane {
        weak var pane: TerminalPane?
    }

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        sounds = defaults.object(forKey: Self.soundKey) as? Bool ?? true
        notifies = defaults.object(forKey: Self.noticesKey) as? Bool ?? true
        for name in [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification] {
            watches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lookSoon() }
            })
        }
    }

    /// How many terminals want the person: the rail's Terminals badge.
    package var count: Int {
        attentions.count
    }

    /// `pane` is heard from now on as the terminal listed under `terminal`, whatever shows it or parks it after.
    func follow(_ pane: TerminalPane, as terminal: String) {
        pane.attention = (terminal, self)
    }

    /// Whether the person is looking at `pane`: it is in sight, in the key window, and the app is in front.
    func watches(_ pane: TerminalPane) -> Bool {
        !pane.isHiddenOrHasHiddenAncestor && active() && key(pane.window)
    }

    /// `pane`, the terminal listed under `terminal`, said `event`: what its program asks of the person decided and said; its
    /// session's end, or its being let go, forgets it.
    func heard(_ event: SessionEvent, from pane: TerminalPane, as terminal: String) {
        switch event {
        case let .screen(asked):
            // Decided on a copy, kept only where it changed anything: a title or a folder told redraws no row.
            var decided = attentions
            let change = decided.heard(asked, of: terminal, watched: watches(pane), at: now())
            guard change != .none else { return }
            attentions = decided
            took(change, of: terminal, pane: pane)
        case .phase(.ended), .phase(.detached):
            forget(terminal)
        default:
            break
        }
    }

    /// A pane came into sight, the window took the keys, or the app came to the front: looked at (``look()``) on the next turn, once
    /// however many did, so a terminal in sight only while a place changes hands within one turn (Terminals shown, then the
    /// terminal a notification named chosen in it) is never taken for one the person saw.
    func lookSoon() {
        guard !panes.isEmpty, !looking else { return }
        looking = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.looking = false
                self?.look()
            }
        }
    }

    /// Every terminal that wants the person and is now looked at wants them no longer.
    func look() {
        for (terminal, held) in panes {
            guard let pane = held.pane else {
                forget(terminal)
                continue
            }
            if watches(pane) { forget(terminal) }
        }
    }

    /// `terminal` wants the person no longer: shown to them, ended, or let go.
    package func forget(_ terminal: String) {
        panes[terminal] = nil
        guard attentions.shown(terminal) else { return }
        notices?.withdraw(terminal)
        onChange()
    }

    private func took(_ change: TerminalAttentions.Change, of terminal: String, pane: TerminalPane) {
        switch change {
        case .none:
            break
        case .cleared:
            panes[terminal] = nil
            notices?.withdraw(terminal)
            onChange()
        case let .raised(attention, asksAloud, saysSomethingNew):
            panes[terminal] = WeakPane(pane: pane)
            onChange()
            if asksAloud, sounds { sound?.play() }
            guard !active() else { return }
            guard saysSomethingNew, notifies, let notices else {
                if asksAloud { bounce() }
                return
            }
            let notice = AttentionNotice(terminal: terminal, title: title(terminal) ?? TerminalsWords.terminal, body: attention.message)
            // One after another, so the newest words are the ones left standing for a terminal.
            posting = Task { [weak self, before = posting] in
                await before?.value
                let posted = await notices.post(notice)
                guard let self else { return }
                if !posted, asksAloud { bounce() }
                // Shown to the person while the system was asked: the notification that just went up is taken back.
                if posted, attentions[terminal] == nil { notices.withdraw(terminal) }
            }
        }
    }

    isolated deinit {
        watches.forEach(NotificationCenter.default.removeObserver)
    }
}

/// The sound a terminal that wants the person makes: macOS's own `Tink`, the shortest and quietest of the system's, played at the
/// volume the person set for alerts.
struct SystemSound: AttentionSound {
    static let name = NSSound.Name("Tink")

    func play() {
        NSSound(named: Self.name)?.play()
    }
}

/// macOS's notifications (`UNUserNotificationCenter`), for the app run from its bundle. The person's leave is asked the first time
/// a notification would be posted, never at launch; refused, it is never asked again (the system keeps the answer) and nothing is
/// posted. A notification makes no sound of its own (the app's is ``SystemSound``) and takes the place of the one before it for the
/// same terminal. Clicking one tells `onOpen` its terminal. Notifications a run before left delivered are removed as it starts.
final class SystemNotices: NSObject, AttentionNotices, UNUserNotificationCenterDelegate {
    private let onOpen: @MainActor (String) -> Void

    /// The notifications of the app in `bundle`; nil where it is not an app's bundle with an identifier, which the system's
    /// notification centre cannot be asked for.
    init?(bundle: Bundle, onOpen: @escaping @MainActor (String) -> Void) {
        guard bundle.bundleIdentifier != nil, bundle.bundleURL.pathExtension == "app" else { return nil }
        self.onOpen = onOpen
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // What wants the person is not kept between launches: neither is a notification of it left by a run that ended badly.
        center.removeAllDeliveredNotifications()
    }

    func post(_ notice: AttentionNotice) async -> Bool {
        await Self.deliver(notice)
    }

    func withdraw(_ terminal: String) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [terminal])
        center.removePendingNotificationRequests(withIdentifiers: [terminal])
    }

    /// `notice` handed to the system where it lets the app post, the person asked where they have not answered yet; whether it
    /// took it.
    private nonisolated static func deliver(_ notice: AttentionNotice) async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: guard (try? await center.requestAuthorization(options: [.alert])) == true else { return false }
        case .denied: return false
        default: break
        }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        do {
            try await center.add(UNNotificationRequest(identifier: notice.terminal, content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }

    nonisolated func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let terminal = response.notification.request.identifier
        Task { @MainActor [onOpen] in onOpen(terminal) }
        done()
    }
}
