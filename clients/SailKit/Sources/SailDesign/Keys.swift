import SailAPI

/// A key and its modifiers, as AppKit's key equivalent takes them (`key` the character the menu matches, `⇧` given with a shifted
/// symbol such as `{`), and as a person reads it (``said``): `shown` is the key printed where it differs from `key` (⇧⌘[ for `{`).
public struct KeyChord: Hashable, Sendable {
    public let key: String
    public let command: Bool
    public let option: Bool
    public let shift: Bool
    public let control: Bool
    let shown: String?

    public init(_ key: String, command: Bool = true, option: Bool = false, shift: Bool = false, control: Bool = false, shown: String? = nil) {
        self.key = key
        self.command = command
        self.option = option
        self.shift = shift
        self.control = control
        self.shown = shown
    }

    /// One chord is another where AppKit would match them alike: how it is printed is no part of it.
    public static func == (one: KeyChord, other: KeyChord) -> Bool {
        (one.key, one.command, one.option, one.shift, one.control) == (other.key, other.command, other.option, other.shift, other.control)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(command)
        hasher.combine(option)
        hasher.combine(shift)
        hasher.combine(control)
    }

    /// As a tooltip and a menu item's hint say it: "⌥⌘1", "⇧⌘[", "F2".
    public var said: String {
        Shortcut.said(shown ?? key, control: control, option: option, shift: shift, command: command) ?? ""
    }

    /// Whether it fires while a terminal holds the keys (DESIGN-SYSTEM.md section 6a, principle 5): only a chord with ⌘ does; a
    /// ⌃-only or ⌥-only chord, a bare key, Escape, Tab, the arrows and Return go to the shell.
    public var firesOverTerminal: Bool {
        command
    }
}

/// Where a shortcut fires (section 6a's Scope): the window wherever it is, or a place or a focus that is so now. "Consistency
/// first, context second": one action has one key everywhere it applies, and a context only says where that is.
public enum KeyContext: String, CaseIterable, Sendable {
    /// The window, whatever it shows.
    case everywhere
    /// Terminals shows.
    case terminals
    /// A thread shows, with its drawers.
    case thread
    /// The place has sibling views to step through: Tabs (the Inbox, a channel's page) or Terminals' terminals.
    case siblings
    /// An open file holds the keys.
    case fileOpen
    /// The Files list holds the keys.
    case filesList
    /// A list of the side panel holds the keys.
    case list
    /// A terminal holds the keys.
    case terminalFocused
    /// The composer holds the keys.
    case composer
    /// A sheet is up.
    case sheet
    /// A form shows as a page (Configure's: a thing made or edited).
    case form
}

/// What a shortcut does: one case an action, the terminals' picks by their place in the list.
public enum KeyAction: Hashable, Sendable {
    case jump, back, forward, sidebar, sidebarAlias
    case home, inbox, tasks, terminals, configure, account
    case quit, hide, minimize
    case closeTab, closeWindow
    case newThread, newChannel, newTerminal
    case files, terminal, expandTerminal
    case previousView, nextView
    case bigger, biggerAlias, smaller, actualSize, latency
    case undo, redo, cut, copy, paste, selectAll, find
    case save, preview
    case newFile, newFolder, rename, delete, download, markAllRead
    case stop, send, confirm
    /// A form's one primary pressed from anywhere on its page; ``save`` presses it too.
    case submitForm
    /// The composer's formatting (section 5, Composer): the words selected, or typed from here on, made strong, stressed, struck,
    /// a link or code; the lines selected made a numbered or a bulleted list, a quote or a code block, and back.
    case bold, italic, strikethrough, link, numberedList, bulletedList, quote, code, codeBlock
    /// This Mac's terminal shown split in two, and the splits' own: focus moved to the split that way, the focused one zoomed to
    /// fill the place and back, every split given an equal share, the nearest divider moved.
    case splitRight, splitDown, zoomSplit, equalizeSplits
    case selectSplitLeft, selectSplitRight, selectSplitAbove, selectSplitBelow
    case moveDividerLeft, moveDividerRight, moveDividerUp, moveDividerDown
    /// Terminals' terminal at this place in its list, from 1; the ninth is the last.
    case pickTerminal(Int)

    /// A name for it that tells it apart, the menu item's identifier.
    public var id: String {
        if case let .pickTerminal(place) = self { return "pickTerminal\(place)" }
        return "\(self)"
    }
}

/// One shortcut: what it does, its title in the menu bar, its chord, and where it fires (one context, or more where 6a's Scope
/// names more: Files in a thread and in Terminals).
public struct KeyBinding: Equatable, Sendable {
    public let action: KeyAction
    public let title: String
    public let chord: KeyChord
    public let contexts: Set<KeyContext>
}

/// Every keyboard shortcut of the app, declared once (DESIGN-SYSTEM.md section 6a, its table): the menu bar binds its items from
/// here, tooltips and menu hints say their keys from here, and a handler that takes a key reads it from here. Nothing declares a
/// key anywhere else (`ci/rules`, `shortcuts`).
public enum Keys {
    private static func bound(_ action: KeyAction, _ title: String, _ chord: KeyChord, _ contexts: KeyContext...) -> KeyBinding {
        KeyBinding(action: action, title: title, chord: chord, contexts: contexts.isEmpty ? [.everywhere] : Set(contexts))
    }

    /// The destinations in the rail's order, each on ⌥⌘ and its place, from 1.
    public static let destinations: [KeyAction] = [.home, .inbox, .tasks, .terminals, .configure]

    public static let all: [KeyBinding] = [
        bound(.jump, "Jump to…", KeyChord("k")),
        bound(.back, "Back", KeyChord("[")),
        bound(.forward, "Forward", KeyChord("]")),
        bound(.sidebar, "Show Sidebar", KeyChord("\\")),
        bound(.sidebarAlias, "Show Sidebar", KeyChord("s", control: true)),
        bound(.home, "Show Home", KeyChord("1", option: true)),
        bound(.inbox, "Show Inbox", KeyChord("2", option: true)),
        bound(.tasks, "Show Tasks", KeyChord("3", option: true)),
        bound(.terminals, "Show Terminals", KeyChord("4", option: true)),
        bound(.configure, "Show Configure", KeyChord("5", option: true)),
        bound(.account, "Account", KeyChord(",")),
        bound(.quit, "Quit", KeyChord("q")),
        bound(.hide, "Hide", KeyChord("h")),
        bound(.minimize, "Minimize", KeyChord("m")),
        bound(.closeTab, "Close", KeyChord("w")),
        bound(.closeWindow, "Close Window", KeyChord("W", shift: true)),
        bound(.newThread, "New Thread", KeyChord("n")),
        bound(.newChannel, "New Channel", KeyChord("n", control: true)),
        bound(.newTerminal, "New Terminal", KeyChord("t")),
        bound(.files, "Show Files", KeyChord("f", option: true), .thread, .terminals),
        bound(.terminal, "Show Terminal", KeyChord("t", option: true), .thread),
        bound(.expandTerminal, "Expand Terminal", KeyChord("e", option: true), .thread),
        bound(.previousView, "Show Previous View", KeyChord("{", shift: true, shown: "["), .siblings),
        bound(.nextView, "Show Next View", KeyChord("}", shift: true, shown: "]"), .siblings),
        bound(.bigger, "Bigger", KeyChord("+"), .terminalFocused),
        bound(.biggerAlias, "Bigger", KeyChord("="), .terminalFocused),
        bound(.smaller, "Smaller", KeyChord("-"), .terminalFocused),
        bound(.actualSize, "Actual Size", KeyChord("0"), .terminalFocused),
        bound(.latency, "Show Latency", KeyChord("l", option: true), .terminals),
        bound(.undo, "Undo", KeyChord("z")),
        bound(.redo, "Redo", KeyChord("Z", shift: true)),
        bound(.cut, "Cut", KeyChord("x")),
        bound(.copy, "Copy", KeyChord("c")),
        bound(.paste, "Paste", KeyChord("v")),
        bound(.selectAll, "Select All", KeyChord("a")),
        bound(.find, "Find…", KeyChord("f"), .fileOpen),
        bound(.save, "Save", KeyChord("s"), .fileOpen, .form),
        bound(.preview, "Show Preview", KeyChord("P", shift: true), .fileOpen),
        bound(.newFile, "New File", KeyChord("n", option: true), .filesList),
        bound(.newFolder, "New Folder", KeyChord("N", shift: true), .filesList),
        bound(.rename, "Rename", KeyChord("\u{F705}", command: false), .list),
        bound(.markAllRead, "Mark All Read", KeyChord("A", shift: true), .list),
        bound(.delete, "Delete", KeyChord("\u{8}"), .list),
        bound(.download, "Download", KeyChord("S", shift: true), .filesList),
        bound(.stop, "Stop", KeyChord("."), .composer),
        bound(.send, "Send", KeyChord("\r", command: false), .composer),
        bound(.confirm, "Confirm", KeyChord("\r", command: false), .sheet),
        bound(.submitForm, "Submit", KeyChord("\r"), .form),
        bound(.bold, "Bold", KeyChord("b"), .composer),
        bound(.italic, "Italic", KeyChord("i"), .composer),
        bound(.strikethrough, "Strikethrough", KeyChord("X", shift: true), .composer),
        bound(.link, "Link…", KeyChord("U", shift: true), .composer),
        bound(.numberedList, "Numbered List", KeyChord("&", shift: true, shown: "7"), .composer),
        bound(.bulletedList, "Bulleted List", KeyChord("*", shift: true, shown: "8"), .composer),
        bound(.quote, "Quote", KeyChord("(", shift: true, shown: "9"), .composer),
        bound(.code, "Code", KeyChord("C", shift: true), .composer),
        bound(.codeBlock, "Code Block", KeyChord("C", option: true, shift: true), .composer),
        bound(.splitRight, "Split Right", KeyChord("d"), .terminals),
        bound(.splitDown, "Split Down", KeyChord("D", shift: true), .terminals),
        bound(.zoomSplit, "Zoom Split", KeyChord("\r", shift: true), .terminals),
        bound(.equalizeSplits, "Equalize Splits", KeyChord("=", control: true), .terminals),
        bound(.selectSplitLeft, "Select Split Left", KeyChord(Arrow.left, option: true), .terminals),
        bound(.selectSplitRight, "Select Split Right", KeyChord(Arrow.right, option: true), .terminals),
        bound(.selectSplitAbove, "Select Split Above", KeyChord(Arrow.up, option: true), .terminals),
        bound(.selectSplitBelow, "Select Split Below", KeyChord(Arrow.down, option: true), .terminals),
        bound(.moveDividerLeft, "Move Divider Left", KeyChord(Arrow.left, control: true), .terminals),
        bound(.moveDividerRight, "Move Divider Right", KeyChord(Arrow.right, control: true), .terminals),
        bound(.moveDividerUp, "Move Divider Up", KeyChord(Arrow.up, control: true), .terminals),
        bound(.moveDividerDown, "Move Divider Down", KeyChord(Arrow.down, control: true), .terminals),
    ] + (1 ... 9).map { place in bound(.pickTerminal(place), "Terminal \(place)", KeyChord("\(place)"), .terminals) }

    /// The arrow keys as AppKit's key equivalents name them.
    public enum Arrow {
        public static let up = "\u{F700}", down = "\u{F701}", left = "\u{F702}", right = "\u{F703}"
    }

    /// The binding of `action`; every action has one.
    public static func binding(_ action: KeyAction) -> KeyBinding {
        guard let found = all.first(where: { $0.action == action }) else { preconditionFailure("no key declared for \(action)") }
        return found
    }

    public static func chord(_ action: KeyAction) -> KeyChord {
        binding(action).chord
    }

    /// Its key as a tooltip says it, only where it fires in `context` (``fires(_:in:)``): a tooltip never names a key that does
    /// nothing there.
    public static func said(_ action: KeyAction, in active: Set<KeyContext> = [.everywhere]) -> String? {
        fires(action, in: active) ? chord(action).said : nil
    }

    /// Whether `action`'s key fires where `active` holds: one of its contexts is one of them (the window's always is).
    public static func fires(_ action: KeyAction, in active: Set<KeyContext>) -> Bool {
        !binding(action).contexts.isDisjoint(with: active.union([.everywhere]))
    }

    /// The action `chord` does where `active` holds, and while a terminal holds the keys only a ⌘ chord does any; nil where none.
    public static func resolve(_ chord: KeyChord, in active: Set<KeyContext>) -> KeyAction? {
        if active.contains(.terminalFocused), !chord.firesOverTerminal { return nil }
        return all.first { $0.chord == chord && fires($0.action, in: active) }?.action
    }
}

/// What ⌘W (``KeyAction/closeTab``) closes now, the tab convention of DESIGN-SYSTEM.md section 6a, principle 4: the file open in the
/// Files with the keys in it or in its tree; else the terminal in front (this Mac's or a Cloud session in Terminals, a thread's
/// Terminal drawer), closed as its own Close closes it; else nothing, the item off, while a company or Terminals show, the window
/// staying (``closeWindow`` closes it); and only with neither showing, the window. The menu item says which.
public enum Closing: Equatable, Sendable {
    case file, terminal, nothing, window

    public static func of(fileHoldsKeys: Bool, terminalInFront: Bool, workShows: Bool) -> Closing {
        if fileHoldsKeys { return .file }
        if terminalInFront { return .terminal }
        return workShows ? .nothing : .window
    }

    /// The File menu's title for it.
    public var title: String {
        switch self {
        case .file: "Close File"
        case .terminal: "Close Terminal"
        case .nothing: Keys.binding(.closeTab).title
        case .window: Keys.binding(.closeWindow).title
        }
    }

    /// Whether ⌘W does anything.
    public var acts: Bool {
        self != .nothing
    }
}
