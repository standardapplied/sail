import SailPanels
import SailTouchLook
import SwiftUI

/// How the thread of an Inbox item is shown beside the list: a compact width pushes it over the list, on the shell's path; a regular
/// width (an iPad, a folded-open phone) shows it to the list's side. Which one is the size class's alone.
enum InboxPlacement: Equatable {
    case push, split

    /// By the page's own width, not the size class: a regular width whose side column is out leaves the page too narrow for two.
    init(width: Double) {
        self = PageSplit.splits(width: width) ? .split : .push
    }
}

/// The item whose thread is shown beside the list, where the width is regular. A compact width holds none: its thread is a page on the
/// shell's path, which the person leaves by Back.
struct InboxSelection: Equatable {
    var open: InboxThread?
    var placement = InboxPlacement.push

    /// The thread shown beside the list: while the width is regular.
    var detail: InboxThread? {
        placement == .split ? open : nil
    }
}
