/// An icon a kit control shows: one of the design's own line icons, or an SF Symbol from the kit's one list (``Symbol``), so no
/// screen names a symbol of its own (DESIGN-SYSTEM.md section 5, IconButton: SF Symbols, one outline weight).
public enum KitIcon: Equatable, Sendable {
    case line(LineIcon)
    case symbol(Symbol)
}

/// Every SF Symbol the app shows, by what it means, each an outline: the one place a symbol's name is written.
public enum Symbol: String, CaseIterable, Sendable {
    case home = "house"
    case inbox = "tray"
    case tasks = "checklist"
    case terminals = "apple.terminal"
    case configure = "slider.horizontal.3"
    case compose = "square.and.pencil"
    case person = "person"
    case plus
    case more = "ellipsis"
    case close = "xmark"
    case check = "checkmark"
    case chevronTrailing = "chevron.right"
    case chevronDown = "chevron.down"
    case chevronBack = "chevron.left"
    case lens = "magnifyingglass"
    case sidebar = "sidebar.left"
    case folder
    case document = "doc"
    case globe
    case clock
    /// Unread threads.
    case bubble = "bubble.left"
    /// Messages, as a search narrows to them: lines of text, apart from a thread's bubble.
    case messages = "text.alignleft"
    case bell
    case archive = "archivebox"
    case leave = "rectangle.portrait.and.arrow.right"
    case pencil
    case splitRight = "rectangle.split.2x1"
    case splitDown = "rectangle.split.1x2"
    case pin
    case info = "info.circle"
    case error = "exclamationmark.circle"
    case send = "arrow.up"
    case hash = "number"
    case people = "person.2"
    case lock
    /// A passkey.
    case key = "key.horizontal"
    /// An email address.
    case mail = "envelope"
    /// The server the app is signed in at.
    case server = "server.rack"
    case addPerson = "person.badge.plus"
    case company = "building.2"
    case agent = "cpu"
    case routine = "clock.arrow.circlepath"
    /// A skill: what an agent has learned to do, a cap (owner, 27 Dec: never a book beside Knowledge's; SF Symbols draws its sparkle
    /// only filled).
    case skill = "graduationcap"
    /// A connector: what reaches another tool for the company's agents.
    case connector = "puzzlepiece.extension"
    case environment = "shippingbox"
    /// A machine or a sandbox: a screen on a stand, its face cleared where it is drawn (``shadesItsFace``).
    case computer = "display"
    case subThreads = "arrow.triangle.branch"
    /// An artifact by its kind (WIRE.md section 4za): a document is ``document``, a page ``globe``.
    case docText = "doc.text"
    case sheet = "tablecells"
    case slides = "rectangle.on.rectangle"
    case pdf = "doc.richtext"
    case code = "chevron.left.forwardslash.chevron.right"
    case image = "photo"
    case data = "curlybraces"
    case share = "square.and.arrow.up"
    case link
    case trash
    /// A channel's board: its tasks in columns.
    case board = "square.split.2x1"
    /// What a company, a person or a channel keeps written down (its knowledge).
    case knowledge = "book.closed"
    /// An editor's undo and redo.
    case undo = "arrow.uturn.backward"
    case redo = "arrow.uturn.forward"
    /// A thread marked done, offered on its menu.
    case done = "checkmark.circle"
    /// A sandbox stopped, offered on its page.
    case stop
    /// A paused agent resumed, its row's hover action.
    case resume = "play"
    /// A company agent's triggers, each led by its kind: a schedule, an event, a webhook, a run by hand.
    case calendar
    case bolt
    case webhook = "point.3.connected.trianglepath.dotted"
    case byHand = "hand.tap"
    /// Copies words: a webhook's address and its secret.
    case copy = "doc.on.doc"
    /// A write that failed, asked again.
    case again = "arrow.clockwise"
    case chevronUp = "chevron.up"
    /// A thread whose agent is paused.
    case paused = "pause.circle"
    /// Nobody to choose from.
    case nobody = "person.slash"
    /// A mention, begun from the composer.
    case mention = "at"
    /// Down to the newest message; with ``left`` and ``right`` (and ``send``, the arrow up) a terminal's arrow keys.
    case down = "arrow.down"
    case left = "arrow.left"
    case right = "arrow.right"
    /// Takes one out of a list: a queued message.
    case remove = "minus.circle"
    case paste = "doc.on.clipboard"
    case hideKeyboard = "keyboard.chevron.compact.down"
    /// A choice among several, not taken and taken; one of many is ``done`` when taken.
    case box = "square"
    case boxTicked = "checkmark.square"
    case ring = "circle"

    /// Drawn as one colour, it shades its face with a second, fainter layer (every screen SF Symbols draws does): where it is drawn
    /// that layer is cleared, so it is an outline as every other symbol is.
    public var shadesItsFace: Bool {
        self == .computer
    }

    /// Points along the line, so it is mirrored right to left.
    public var mirrors: Bool {
        [.chevronTrailing, .chevronBack, .sidebar, .leave].contains(self)
    }
}
