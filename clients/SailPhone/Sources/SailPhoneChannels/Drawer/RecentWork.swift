import Foundation
import SailPhoneSession
import SailPhoneShell
import SailSession
import SwiftUI

/// The drawer's Recents as the channels feature hands it to the shell: the shell's own rows, told which of the places are threads
/// whose agent's turn is open, as the store holds them. It reads nothing: the places are the device's, at most ``Recents``' few,
/// and what it says of each is what the store already holds (a thread it holds, or one of the running threads it has read).
struct RecentWorkSection: View {
    let shell: PhoneShellModel
    let session: PhoneSession

    var body: some View {
        Watching(session, [.threads, .thread, .running]) { store in
            DrawerRecents(model: shell, working: RecentWork.working(shell.recents, store, now: Date()))
        }
    }
}

/// Which of the places kept are threads at work, apart from how the drawer draws them.
enum RecentWork {
    /// The ids of the threads of `recents` whose agent's turn is open (``ThreadRowFacts/Lead/working``), as `store` holds them; a
    /// thread something needs the person on is not said to be at work here, and a terminal never is.
    @MainActor
    static func working(_ recents: [Recent], _ store: SessionStore, now: Date) -> Set<String> {
        var working = Set<String>()
        for recent in recents where recent.kind == .thread {
            guard let thread = store.held(thread: recent.place) ?? store.runningThreads?.threads.first(where: { $0.id == recent.place }) else { continue }
            if case .working? = store.row(of: thread, now: now).lead { working.insert(recent.place) }
        }
        return working
    }
}
