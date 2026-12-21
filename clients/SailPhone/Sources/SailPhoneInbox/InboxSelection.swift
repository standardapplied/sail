import SailPanels
import SailTouchLook
import SwiftUI

/// How the thread of an Inbox item is shown beside the list: a compact width pushes it over the list; a regular width (an iPad, a
/// folded-open phone) shows it to the list's side. Which one is the size class's alone.
enum InboxPlacement: Equatable {
    case push, split

    /// By the page's own width, not the size class: a regular width whose side column is out leaves the page too narrow for two.
    init(width: Double) {
        self = PageSplit.splits(width: width) ? .split : .push
    }
}

/// The item whose thread is open, and where it shows. One thread is open at a time; a width that changes (the phone unfolded, an
/// iPad's window resized) moves it from the page pushed to the side or back, and keeps it.
struct InboxSelection: Equatable {
    var open: InboxThread?
    var placement = InboxPlacement.push

    /// The thread pushed over the list: while the width is compact.
    var pushed: InboxThread? {
        placement == .push ? open : nil
    }

    /// The thread shown beside the list: while the width is regular.
    var detail: InboxThread? {
        placement == .split ? open : nil
    }

    /// A thread chosen, or the one that takes the place of the item open as it leaves (`byItself`, the person's choice none): beside
    /// the list that thread is shown in place of the other; over it, nothing is swapped under a thread the person is reading.
    mutating func choose(_ thread: InboxThread?, byItself: Bool) {
        if byItself, placement == .push { return }
        open = thread
    }

    /// The pushed thread left by Back.
    mutating func pop() {
        open = nil
    }
}
