import SailPanels

/// What the launch arguments ask of the Inbox, to see it in the states worth seeing with no one to tap it:
///
///     -inbox-tab open|snoozed|done   the list chosen
///     -inbox-open                    the first row's thread opened, once the rows arrive
struct InboxLaunch: Equatable {
    var tab = InboxTab.open
    var opensFirst = false

    init(arguments: [String]) {
        var arguments = arguments.makeIterator()
        while let argument = arguments.next() {
            switch argument {
            case "-inbox-tab": tab = arguments.next().flatMap(InboxTab.init(rawValue:)) ?? .open
            case "-inbox-open": opensFirst = true
            default: break
            }
        }
    }
}
