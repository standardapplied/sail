import Foundation
import SailAPI
import SailPanels

/// A drive script: steps run in order once the preview's session attached. Each step is one
/// object naming one action; `name` labels it in the report and its saved image.
struct Script: Decodable {
    let steps: [Step]
    /// A failed step is recorded and the next one runs: a script whose frames each set their own
    /// state shows every frame whatever fails, and fails at its end naming every failed step.
    var goesOn: Bool?
    /// The name of the last step of the script's opening, which a run of chosen steps (`--steps`)
    /// runs first: what every later part of the script stands on, such as the sign-in.
    var opening: String?

    /// The offsets of the steps a launch runs: every step when `chosen` is nil; otherwise the
    /// opening's, then every later step whose name starts with one of `chosen`; a `FROM..` every
    /// step from the first whose name starts with FROM to the script's end, and a `FROM..TO` to the
    /// last whose name starts with TO. A prefix no step's name starts with, a TO before its FROM, an
    /// opening no step is named, or a choice of only steps inside the opening, is said rather than
    /// run as nothing or as the opening alone.
    func plan(choosing chosen: [String]?) throws(PlanRefused) -> [Int] {
        guard let chosen else { return Array(steps.indices) }
        let names = steps.map { $0.name ?? "" }
        var opened = -1
        if let opening {
            guard let last = names.firstIndex(of: opening) else { throw PlanRefused(reason: "no step is named \(opening), the script's opening") }
            opened = last
        }
        func starting(_ prefix: String) throws(PlanRefused) -> [Int] {
            let matching = names.indices.filter { !prefix.isEmpty && names[$0].hasPrefix(prefix) }
            guard !matching.isEmpty else { throw PlanRefused(reason: "no step's name starts with \"\(prefix)\"") }
            return matching
        }
        var picked = Set<Int>()
        for item in chosen {
            let bounds = item.components(separatedBy: "..")
            guard bounds.count <= 2 else { throw PlanRefused(reason: "\(item) is not PREFIX, FROM.. or FROM..TO") }
            let from = try starting(bounds[0])
            guard bounds.count == 2 else {
                picked.formUnion(from)
                continue
            }
            let last = try bounds[1].isEmpty ? names.count - 1 : starting(bounds[1]).last ?? 0
            guard last >= from[0] else { throw PlanRefused(reason: "no step starting \"\(bounds[1])\" comes after the first starting \"\(bounds[0])\"") }
            picked.formUnion(from[0] ... last)
        }
        let later = picked.filter { $0 > opened }.sorted()
        guard !later.isEmpty else { throw PlanRefused(reason: "\(chosen.joined(separator: ",")) chooses only steps of the script's opening, which runs anyway") }
        return Array(0 ..< opened + 1) + later
    }
}

/// Why a script's steps cannot be chosen as asked.
struct PlanRefused: Error {
    let reason: String
}

struct Step: Decodable {
    var name: String?
    /// Text typed one key at a time, through the window's `sendEvent` and the input context;
    /// `{private}` in it is the run's private folder (``Driver/privateFolder``).
    var type: String?
    /// A key pressed with `modifiers` ("control", "option", "shift", "command"): a letter, a digit,
    /// or "enter", "escape", "tab", "backspace", "arrowUp", "arrowDown", "arrowLeft", "arrowRight".
    var press: String?
    var modifiers: [String]?
    /// The window is at the place these parts say, outermost first ("# app", "Launch checklist"), within `seconds` (5 by
    /// default).
    var place: [String]?
    /// Settings is open at the page these parts say, outermost first ("Agents", "Deal desk"), within `seconds` (5 by default);
    /// with none, it is closed.
    var settingsPlace: [String]?
    /// Settings closed by its close button's action, the main window key again, within `seconds` (5 by default).
    var settingsClose: Bool?
    /// The window's title, as Mission Control, ⌘` and the Window menu name it.
    var windowTitle: String?
    /// The control of the rail, the band or a side panel whose accessibility identifier this is (`ShellIDs`: "rail.inbox",
    /// "band.back", "panel.channel.c1") pressed as VoiceOver presses it, once the window holds it within `seconds` (5 by default).
    var axPress: String?
    /// The control whose accessibility identifier this is clicked as a person clicks it, at the middle of its frame, once a window
    /// shown holds it within `seconds` (5 by default), the main one or a kit menu's box (a menu row by its id): the click goes where
    /// that window's hit test sends it. An ordinary button of the main window is pressed instead (``Driver/pressedByAxClick(_:)``).
    var axClick: String?
    /// The menu trigger whose accessibility identifier is `[0]` opened by a real click and put away `[1]` times over, each put away
    /// in turn by a click on the trigger and by Esc, the next click coming 0 to 150 ms after (spread over the times): every click
    /// opens the menu. `section:<id>` names the action of the side panel's section head of that identifier (``sectionAction``).
    var menuStress: [String]?
    /// The action of the side panel's section head whose accessibility identifier this is ("panel.terminals.mac", This Mac's `+`)
    /// clicked as a person clicks it, at the middle of its 20 slot at the head's trailing end, within `seconds` (5 by default): the
    /// slot takes a click with no pointer over it, so no hover need be made first.
    var sectionAction: String?
    /// The words of the side panel's section head whose accessibility identifier this is clicked as a person clicks them, 24 in
    /// from the head's leading edge, within `seconds` (5 by default): what folds it, or, while a menu shows, a click outside it.
    var sectionWords: String?
    /// The system's folder chooser, which runs outside the app, answered from now on with this folder (`{home}` the home), ""
    /// for Cancel, through Terminals' seam: everything around it is real events.
    var chooseFolderAnswer: String?
    /// The folder chooser last opened at this folder (`{home}` the home).
    var chooseFolderAsked: String?
    /// Terminals' side panel says this under This Mac's rows (why a folder chosen made no terminal), "" for nothing, within
    /// `seconds` (5 by default).
    var terminalsNote: String?
    /// The item of the menu bar's File menu of this title chosen, as AppKit chooses one once it validates it on.
    var fileMenuItem: String?
    /// The item of the File menu of this title's action sent as the menu sends it after its tracking, with no highlight's blink spinning the run loop first.
    var fileMenuSend: String?
    /// Terminals' side panel's sections folded, by name ("mac", "cloud"), within `seconds` (5 by default).
    var terminalsFolded: [String]?
    /// Where across the control `axClick` clicks, as a share of its width from its leading edge (0.5, its middle, by default): a
    /// segmented control's second of three segments at 0.5, its first at 0.17.
    var across: Double?
    /// The theme chosen: "light", "dark" or "auto" (System).
    var theme: String?
    /// The app's look changed as the system changes it, to the other look and back, each drawn, then the system's look again:
    /// what holds the keys, and the place shown, are judged unchanged (a change of look changes colours only).
    var switchLook: Bool?
    /// The row whose accessibility identifier this is right-clicked as a person right-clicks it, 24 pt in from its leading edge and
    /// half a one-line row down from its top.
    var axRightClick: String?
    /// The element whose accessibility identifier this is double-clicked at its middle with real mouse events (a header's title).
    var axDoubleClick: String?
    /// The element whose accessibility identifier is `[0]` offers exactly the custom actions named `[1...]` to VoiceOver, in any
    /// order, within `seconds` (5 by default): a row's actions, whatever the pointer shows.
    var axOffers: [String]?
    /// The window holds no element whose accessibility identifier this is, within `seconds` (5 by default): what a header does not
    /// offer where its action cannot apply.
    var axAbsent: String?
    /// The row or card whose accessibility identifier this is right-clicked as `axRightClick` clicks it, and no kit menu opens
    /// within a second: a sheet over the window, or nothing to offer.
    var axRightClickOpensNothing: String?
    /// Right-clicks as a person makes them in this Mac's terminal shown, 40 pt in from its leading edge at each of these distances
    /// from its top: each opens the terminal's own menu, which is put away unchosen, and no kit menu.
    var terminalRightClicks: [Double]?
    /// The window holds the element whose accessibility identifier is this ("tasks.card.<thread>"), within `seconds` (5 by default).
    var axFinds: String?
    /// The element whose accessibility identifier is `[0]` says `[1]` to VoiceOver (its label), within `seconds`
    /// (5 by default): Settings ▸ Company's name ("configure.company.name").
    var axSays: [String]?
    /// The custom action named `[1]` of the control whose accessibility identifier is `[0]` performed as VoiceOver performs it
    /// ("Rename" on "panel.cloud.<thread>/<session>"), once the window holds it within `seconds` (5 by default).
    var axAction: [String]?
    /// The thread shown has these drawers open, in the order opened ("terminal", "files"), within `seconds` (5 by default).
    var threadDrawers: [String]?
    /// Whether the band's Back and Forward are on, `[back, forward]`, within `seconds` (5 by default).
    var canGo: [Bool]?
    /// Whether the band's search line is the jump field, within `seconds` (5 by default).
    var jumpOpen: Bool?
    /// The jump field's rows start with these titles, in order, within `seconds` (5 by default).
    var jumpLists: [String]?
    /// The jump field's rows include these titles, in any order, within `seconds` (5 by default).
    var jumpHas: [String]?
    /// The jump field's row of this title clicked with real mouse events.
    var jumpChoose: String?
    /// The destination the rail chooses, within `seconds` (5 by default): "home", "inbox", "tasks", "terminals", or "none".
    var railChosen: String?
    /// The pointer put on this destination's rail icon ("home", "terminals"), as SwiftUI's hover tells it, until its tooltip, the
    /// app's card, saying the destination's name, is up within `seconds` (5 by default); "" takes it off every icon and puts the
    /// card away.
    var railTip: String?
    /// The kit menu that shows offers rows of these titles, in order, within `seconds`.
    var menuOffers: [String]?
    /// The row of this title of the kit menu that shows chosen, as a click on it chooses it.
    var menuChoose: String?
    /// The menu shown's row of this title opens its submenu, as → on it does.
    var menuSubmenu: String?
    /// Files beside the Cloud session Terminals shows, as its header's Files shows or hides them, within `seconds` (5 by default).
    var terminalsFiles: Bool?
    /// The window taken off screen or brought back as a person does it: "close" (its close button's action, which hides it),
    /// "reopen" (the Dock icon's), "key" (brought forward as a sheet's tell or the Window menu brings it), "hide" (⌘H's, the app
    /// hidden) or "unhide"; or "front", the app made active and its window key, as the steps after expect.
    var windowAway: String?
    /// Whether Channels is off screen, its board, Environment and inbox let go and its rows' times stopped; or back, its times said
    /// again; within `seconds` (5 by default).
    var channelsOffScreen: Bool?
    /// Whether the section shown shows its left panel beside its content, within `seconds` (5 by default).
    var sidebarShown: Bool?
    /// What holds the window's keys, within `seconds` (5 by default): `terminal` (a terminal), `jump` (the jump field), `threads`
    /// (the Channels section's threads list), `field` (a text field, such as a row's rename) or `window` (no view).
    var keysWith: String?
    /// The drawable count from now on, 2 or 3.
    var drawables: Int?
    /// Waits until a line the terminal drew, trimmed, equals this, within `seconds` (10 by default).
    var line: String?
    /// How long a step that waits waits at most, where it says so; its own budget in `ci/drive`'s hang watcher, plus 30.
    var seconds: Double?
    /// No output waited longer than this many ms to be shown, nor was the main thread held longer
    /// over the measure, each net of the drive's own thread's stall during it.
    var shownWithin: Double?
    /// Types `measure` keys, one each `interval` ms (50 by default), and records the latency.
    var measure: Int?
    var interval: Int?
    /// Measures the renderer's CPU side in this release build: a full 200x60 redraw's p95 must be
    /// 4 ms or less.
    var bench: Bool?
    /// ⌥⌘L, then the latency overlay must show its figures.
    var latencyOverlay: Bool?
    /// Starts the latency from nothing.
    var resetLatency: Bool?
    /// The host holds, live, no session of this Mac's that no terminal holds (``Driver/heldAtHost(within:)``).
    var heldAtHost: Bool?
    /// Says what the system reports of this process now (``MachineState``) and fails unless it was
    /// launched as a person's Sail is: a foreground application whose parent is launchd and whose
    /// main thread is user-interactive.
    var machineState: Bool?
    /// Makes the flood's bytes, once, at ``Driver/floodFiles``.
    var floodFile: Bool?
    /// Waits until the session is attached; false, until it is not.
    var attached: Bool?
    /// The place shown as a person shows it: "account" (Settings' Account, through the user menu), "home", "inbox" or "terminals" (clicked on the
    /// rail), or, signed out, "welcome" (the welcome shown again).
    var select: String?
    /// The control plane's address, typed into the welcome's field (Change pressed first when
    /// another screen shows).
    var address: String?
    /// Typed into the welcome's ticket field (Enroll with a Ticket pressed first on Welcome back),
    /// and nothing pressed: a made-up ticket the goldens answer, never one the server minted.
    var typeTicket: String?
    /// The rail offers these controls, by their accessibility identifiers' last part ("company", "home", "inbox", "terminals",
    /// "account"), in the rail's order.
    var rail: [String]?
    /// The welcome in a state as the page draws it, for its frames: "welcome", "connecting",
    /// "unreachable", "enroll", "creating", "signing-after-enrolling", "ticket-refused", "back",
    /// "signing-in", "cancelled", "ended"; and two the page does not draw, Touch ID cancelled on
    /// Enroll and after enrolling, "cancelled-creating" and "cancelled-after-enrolling"; "none" puts
    /// back what this Mac's memory chooses.
    var welcomeShows: String?
    /// What the software passkey answers from now on: "credential", "none" or "cancel".
    var passkey: String?
    /// Waits until what is shown (the welcome signed out, else the Account pane) contains this, or,
    /// with `exactly`, equals these lines.
    var pane: String?
    var exactly: [String]?
    /// The step runs only on a signed build, or only on an unsigned one; skipped otherwise.
    var signed: Bool?
    /// The sheet on the window answered with its button of this title, the sheet saying `asking`
    /// when given; "none": no sheet asks within a second.
    var sheet: String?
    var asking: String?
    /// The goldens' control plane answers this route (`["GET /v1/passkeys", "passkeys"]`) as that golden from now on.
    var golden: [String]?
    /// The controls' gallery sheet of this name ("button", "field", "keycap", "spinner") shot in
    /// every state and look, cut into `<control>-<state>-<look>.png`.
    var kit: String?
    /// The kit's SwiftUI sheet (`KitSheet`), each page in a window of its own in each look, and a kit menu opened in it for real;
    /// each page taken as `<page>-<look>.png` when every frame is asked for.
    var kitGallery: Bool?
    /// The chosen terminal says ending it may end a program (true: the cursor has left the shell's
    /// marked prompt, as a command it runs moves it), within `seconds` (10 by default): a close sent
    /// before the shell has answered a command's Return finds the cursor still at the prompt.
    var mayEndAProgram: Bool?
    /// This route's answers are held, from now on, until `releaseAnswers` names it.
    var holdAnswers: String?
    /// The answers held for this route are given now, and its later ones at once.
    var releaseAnswers: String?
    /// Loader `<id>`'s showings (``LoaderLog``) counted from now on: a skeleton standing for a list, a page or a conversation
    /// while it is read.
    var loaderWatched: String?
    /// `[id, stage]`: loader `id` stands at this stage within `seconds` (5 by default): `quiet`, `skeleton`, `slow` (its line saying
    /// what it waits on), or `gone` once its content took its place.
    var loaderIs: [String]?
    /// `[id, count]`: loader `id` showed its skeleton exactly this many times since it was watched; `0`, a fast answer never
    /// showed one, not merely none at the end.
    var loaderShown: [String]?
    /// The window's frame made `[width, height]`, its top left kept: each frame shot at the
    /// design's size.
    var window: [Double]?
    /// The window's frame made the least it takes (`ShellApp.least`), its top left kept.
    var leastWindow: Bool?
    /// The button of this title shown in the window pressed ("Create", "Cancel", "Continue"), as every step here that says a
    /// button is pressed does it (``Driver/press(_:named:within:)``): one hidden, off, in flight or covered fails the step.
    var clickButton: String?
    /// Who holds the keys among the open thread's parts, within `seconds`: "tree", "file", "composer", "terminal" or "neither".
    var threadKeysIn: String?
    /// The open thread's Files' toasts each say one of these words, within `seconds`.
    var threadToasts: [String]?
    /// A proxy answers this route ("GET /v1/channels/…/threads?limit=50") with a 502 from now on;
    /// empty, no route.
    var proxyFails: String?
    /// The drive's runner door's workspace folder (a path under `/home/dev/workspace`, "" the root)
    /// holds these entries from now on, a trailing "/" a folder, its watchers told.
    var filesFolder: String?
    var filesEntries: [String]?
    /// The files panel shows this many rows, within `seconds` (10 by default).
    var filesRows: Int?
    /// The door ends every files connection with this record and code (`workspace_stopped`).
    var filesEnd: [String]?
    /// `[row, action]`: the files panel's row's action run as its menu item runs it.
    var filesAct: [String]?
    /// `[name, row]`: a file of this name and 600 KiB, made on this Mac, dropped on the row ("" past
    /// the rows), as a drag from Finder drops it.
    var filesDropFile: [String]?
    /// `[name, KiB]`: the workspace holds a file of this name and size at its root, listed there.
    /// From here downloads land in a scratch folder of this Mac, emptied now, and Show in Finder
    /// is the drive's own: no step writes to the person's Downloads or brings Finder forward.
    var downloadFile: [String]?
    /// File `[name, text]` under the workspace's root now holds `text`: written as an agent would.
    var fileWrite: [String]?
    /// The file `name` under the root opened from the tree into the thread's file pane.
    var fileOpen: String?
    /// The file pane shows exactly this text, typed in once whole, within `seconds`.
    var fileShows: String?
    /// Typed at the end of the file pane's text.
    var fileType: String?
    /// The file pane is unsaved (true) or clean (false).
    var fileUnsaved: Bool?
    /// The file pane's find bar shows (true) or not (false), within `seconds`.
    var fileFindBar: Bool?
    /// The file pane's own text holds the keys (true), not merely something in the pane, within `seconds`.
    var fileTextHasKeys: Bool?
    /// The files panel's tree shows a row of this name (of this path under the root when it holds a
    /// "/"), within `seconds`.
    var filesRowShown: String?
    /// The workspace's file `[name, text]` holds exactly this text, within `seconds`.
    var fileHolds: [String]?
    /// The file pane closed, as its × is pressed: a clean pane closes at once.
    var fileClose: Bool?
    /// The whole screen in both looks, a sheet over the window included, saved as `window/<this>`.
    var shotScreen: String?
    /// The chosen terminal's session kept for `listed`.
    var remember: Bool?
    /// The session `remember` kept is listed live by the host, or not, within `seconds`.
    var listed: Bool?
    /// The chosen terminal's cursor blinks: two frames a blink apart differ only in the cursor's cell;
    /// unfocused, nothing is drawn and nothing wakes; blinking, its display link does not fire; the
    /// wakeups a second are reported.
    var blink: Bool?
    /// Another copy of Sail's host and this app (the host-held, host-used and host-handed runs): "kept" (it has a
    /// client, so the app asked nothing of it, ended nothing and said what holds it), "free" (the
    /// host serving lists no session with a client: a client that quit has been seen to leave),
    /// "ended" (every live session of that host is ended, so it holds nothing). Of a host from
    /// before the handover: "replaced" (no client and nothing live: the app ended it without a word,
    /// and the host it started serves, the only one), "used" (a live session and no client: the app
    /// ended nothing and said nothing, the host lists the session and replays its bytes). Of one
    /// that hands over: "handed" (no client: asked, it became this build's copy without a word, the
    /// only host, and the app started none), "carried" (so handed over, it still lists its live
    /// session, whose bytes replay). Of the previous release's, staged from before the handover (the released-host runs):
    /// "released" (the app kept it, the only host, and it lists the session `ci/drive` made on it live).
    var otherHost: String?
    /// The chosen terminal's session detached and attached again, as a terminal put away and shown again is, and then the
    /// screen it draws holds each of these lines exactly once: a host that names no point to resume from replays the session
    /// whole, drawn on a cleared screen, never on top of the one kept.
    var reattach: [String]?
    /// `[session, columns, rows]`: the drive's runner door holds that session's pty at that size from now on, its keyboard with a
    /// client not this app's, as another device writing at that size leaves it.
    var doorSizes: [String]?
    /// The terminal shown settled, within `seconds` (10 by default): its screen at the size its view fits ("view", this client
    /// writing, and the door's pty at it where the door serves it), or at the door's pty size while another client writes ("pty").
    var terminalSettles: String?
    /// The terminal the steps act on settles at its view's size, and its program reads that size from its pty: `stty size`, typed
    /// at its prompt, prints it, within `seconds` (10 by default).
    var ptyFollows: Bool?
    /// The terminal the steps act on shows its session as this app's one attachment of it, within `seconds` (10 by default): the
    /// drive's runner door attached it once and it never left, and its pane attached once, wherever it was shown since (a thread's
    /// Terminal drawer, Terminals).
    var oneAttachment: Bool?
    /// A file of this name made on this Mac dropped on the terminal shown, as AppKit hands a drop to it, within `seconds` (10 by
    /// default): this Mac's path typed in its shell, or a Cloud session's stored path typed once it landed in its drops folder.
    var terminalDropFile: String?
    /// The runner's door prints this line in the Cloud session shown, which shows it within `seconds` (10 by default).
    var terminalPrints: String?
    /// The Cloud session shown was typed text ending in this (`<session>` its name) within `seconds` (10 by default).
    var terminalTyped: String?
    /// This text the terminal shows ⌘-clicked as a person clicks it: a path in it opens in the Files beside.
    var fileCommandClick: String?
    /// The Files' file pane is open at this line, its band and its caret there, within `seconds` (10 by default).
    var fileAtLine: Int?
    /// The first text the terminal shows ⌘-clicked, which opens the second, the address, within `seconds` (5 by default).
    var urlCommandClick: [String]?
    /// A right-click on the terminal shown opens its menu, offering these items ("-" a separator), put away unchosen.
    var terminalMenu: [String]?
    /// The divider on the Files' inner edge dragged this many points outward, the Files that much wider, within `seconds`.
    var filesWiden: Double?
    /// The file open stands "beside" the tree (both shown, side by side, its title without Show Files) or "over" it (its title
    /// with Show Files), within `seconds` (5 by default); either way its title shows Close.
    var fileStands: String?
    /// The file's Show Files pressed: the tree comes forward, the file kept behind it.
    var fileShowBehind: Bool?
    /// The file's Close (×) pressed: it closes, within `seconds` (5 by default).
    var fileCloseClick: Bool?
    /// A file of this Mac called so dropped on the terminal shown as AppKit hands a drop to it, not waited on to land.
    var terminalDropUnlanded: String?
    /// The Files shown have toasts saying each of these, within `seconds` (10 by default).
    var filesToastsSay: [String]?
    /// No file is open in the Files shown, within `seconds` (5 by default), as Escape or Close leaves them.
    var fileGone: Bool?
    /// The keys are with the Files' "tree" or "file", within `seconds` (5 by default).
    var fileKeys: String?
    /// The file says this in its sentence, where it holds no text, within `seconds` (10 by default).
    var fileSays: String?
    /// The divider at the file's leading edge dragged this many points outward: the file that much wider, within `seconds`.
    var fileWiden: Double?
    /// `[where, name]`: a file of this Mac called `name` dragged to the Files shown and let go at `where`, handed to the view
    /// AppKit finds there (``FilesDrag``): "head", "middle", "bottom", "row:<name>" or "file"; then, within `seconds` (10 by
    /// default), it is in the folder `into` names ("" the folder the tree shows).
    var dropAt: [String]?
    var into: String?
    /// The tree chose the row of this name, within `seconds` (10 by default), as a ⌘-clicked file opened beside it is revealed.
    var filesChosen: String?
    /// The tree's head names the folder it shows so, within `seconds` (10 by default).
    var filesHeadSays: String?
    /// The tree's head's Up One Level pressed: the tree shows another folder within `seconds` (10 by default).
    var filesUpClick: Bool?
    /// The Window menu lists these terminals, within `seconds` (5 by default).
    var windowMenuTerminals: [String]?
    /// The door's other client lets go of this session's keyboard.
    var doorReleases: String?
    /// The drive's runner reports `[0]` (and `[1]`, its script, "" for none) in front of the Cloud session Terminals shows
    /// (SAILPT10 `Program`; "" and "" the shell) to every client attached to it, again until that session's row in the side panel
    /// shows the family `[2]`, within `seconds` (10 by default).
    var doorProgram: [String]?
    /// `[session, columns, rows, seconds?, redraw?]`: the drive's runner door holds that session live (where it does not already), its pty at that size and its
    /// keyboard free; its next attach replays a full-screen frame drawn at that size (`OLD-FRAME` on every row) in six chunks that
    /// many seconds apart (0.15 by default), and once the keyboard's holder gives the pty its own size the program draws `REDRAWN`,
    /// as one redraws on `SIGWINCH`, `redraw` seconds later (none by default).
    var doorReplaysSlowly: [String]?
    /// The drive's runner door parks keyboards as the host does (a parked connection lets go of the one it holds, one shown again
    /// takes a free one back), or only records presence.
    var doorParksKeyboards: Bool?
    /// This session's program exits at the drive's runner door (`exited(0)`).
    var doorExits: String?
    /// `[session, n, left?]`: the drive's runner door attached that session `n` times in all and saw `left` of them leave (none by
    /// default), within `seconds`.
    var doorAttaches: [String]?
    /// The drive's runner door holds these sessions live from now on, as ones their person opened from another Mac.
    var doorHolds: [String]?
    /// What the terminal shown shows is watched from now on, every frame (``PaneWatch``).
    var watchPane: Bool?
    /// Since the watch began, no banner offering Take keyboard showed over the terminal shown.
    var noKeyboardBanner: Bool?
    /// `[shown, never]`: within `seconds`, the terminal shown, seen concealed since the watch began, first showed its screen holding
    /// the first, and no frame of a shown screen since the watch began held the second.
    var firstShown: [String]?
    /// The terminal shown's own banner says this within `seconds` (5 by default), "" for nothing.
    var paneSays: String?
    /// The terminal shown's loader shows these lines within `seconds` (5 by default), its cursor and dots moving where they may (not with motion reduced or the window off screen): none, its
    /// ground alone or its screen shown.
    var paneLoader: [String]?
    /// The terminal shown's loader shows this first line within `seconds` (5 by default), its cursor and dots moving where they may, whether or
    /// not it has added its slow line yet: read however late a slow machine reads it.
    var paneLoaderSaid: String?
    /// This session's attaches at the drive's runner door go unanswered until ``doorReleasesAttaches`` names it: the app waits in
    /// its connecting on no clock but its own.
    var doorHoldsAttaches: String?
    /// This session's held attaches at the drive's runner door are answered now.
    var doorReleasesAttaches: String?
    /// The terminal shown's last screen is washed with its ground while it reconnects (true), or not (false), within `seconds`
    /// (5 by default).
    var paneLostWashed: Bool?
    /// The terminal shown's screen shows within `seconds` (10 by default), and its first attach said nothing in its loader unless
    /// its screen took ``Look/Timing/skeletonDelay`` or longer to show: a fast attach flashes nothing. The time it took is said.
    var fastAttachQuiet: Bool?
    /// Every connection attached to this session at the drive's runner door is cut, as a network that went away cuts it.
    var doorCuts: String?
    /// This session's next attach at the drive's runner door replays nothing, and its program redraws at once as the keyboard's
    /// holder gives it its size: an attach as fast as the door can make one.
    var doorRedraws: String?
    /// These sessions' attaches and leavings at the drive's runner door are noted now, for ``doorUnchanged``.
    var doorMark: [String]?
    /// These sessions were attached and left at the drive's runner door no more times than when ``doorMark`` noted them: each the
    /// one attachment it was, wherever it showed since.
    var doorUnchanged: [String]?
    /// The terminal shown holds this session within `seconds` (5 by default).
    var paneSession: String?
    /// File ▸ Close says this as the menu validates it now, " (off)" after it where it does nothing, within `seconds`.
    var fileMenuClose: String?
    /// `[session, "true" | "false"]`: Terminals' Cloud row of that session says Open elsewhere, or not, within `seconds`.
    var cloudElsewhere: [String]?
    /// Another client of this Mac's host takes the chosen terminal's keyboard, giving the pty no size, and the terminal takes it
    /// back at the pty's own size: the program in it, which prints `WINCHED` on each `SIGWINCH`, prints it exactly once within
    /// `seconds` (10 by default), as becoming the writer asks the program to redraw (WIRE.md 4n, I27).
    var winchOnTake: Bool?
    /// Someone else takes this session's keyboard at the drive's runner door and lets it go, then a key takes it back: the door
    /// hears the pty's own size from the app exactly once, within `seconds` (10 by default), its pty left at it (WIRE.md 4n, I27).
    var doorTakenBack: String?
    /// What the terminal the steps act on has heard is marked: its grid's changes, its `WINCHED` lines, the door's sizes for a
    /// Cloud session (``motionResized``).
    var motionMark: Bool?
    /// Once every motion has come to rest, the terminal's grid changed this many times since the mark, and its program heard as many
    /// sizes (its `WINCHED` lines where one prints them, the door's for a Cloud session), within `seconds` (10 by default): a pane
    /// moving beside it resizes it once, at the start of its motion, never frame by frame.
    var motionResized: Int?
    /// Reduce Motion on, or as the system's setting has it, for the steps after, as the app follows the setting.
    var motionReduced: Bool?
    /// `[name, action]`: `action` ("sidebar", "files") with its motion slowed, the window taken at four moments across it as
    /// `window/<name>-1.png` … `-4.png` where every frame is asked for; else the action alone.
    var motionFrames: [String]?
    /// The app's window as the screen shows it (`screencapture -l`, so what AppKit draws in the
    /// title bar and the Metal layers are in it), in the light look and the dark, saved as
    /// `window/<this>-light.png` and `-dark.png` beside the runs' folders.
    var shot: String?
    /// Every process of this account whose command line holds this is ended (`pkill -U <uid> -f`);
    /// none running is no failure.
    var kill: String?
    /// This Mac's terminal shown is in a split of `[0]` terminals, the one `[1]` in its reading order (from 0) focused, within
    /// `seconds` (5 by default): each terminal's frame the model's to the point, the others hidden, every one but the focused
    /// washed, the focused one holding the keys, the split's rows together in the side panel and the focused one's chosen; `[0]` of
    /// 1, the terminal alone, filling the room.
    var splits: [Int]?
    /// The shown split is zoomed (its focused terminal alone filling the room), or not.
    var splitZoomed: Bool?
    /// The shown split's terminals have equal shares, by weight (``SplitView/equalize(in:minimum:scale:)`` would change nothing).
    var splitsEqual: Bool?
    /// The shown split's terminal at this place in its reading order clicked as a person clicks it, in its middle.
    var clickSplit: Int?
    /// The shown split's divider at `[0]` (its layout's, depth first) dragged `[1]` points along its axis by the pointer, from its
    /// middle: it moves that far, the terminals each side resizing.
    var dragDivider: [Double]?
    /// ⌃⌘ and the arrow `[0]` ("arrowLeft") pressed: the focused split's nearest divider across that way moves `[1]` points, and
    /// no other.
    var dividerKey: [String]?
    /// `[1]` drawn as a line of the shown split's terminal at `[0]` in its reading order, within `seconds` (10 by default).
    var splitLine: [String]?
    /// A file `[1]` made on this Mac dropped at the middle of the shown split's terminal at `[0]`, onto the pane the window finds
    /// there, as AppKit hands a drag from Finder: its path typed at that terminal's prompt.
    var splitDrop: [String]?
    /// The side panel's row of this Mac's terminal titled this clicked as a person clicks it.
    var terminalRowClick: String?
    /// The side panel's row of this Mac's terminal titled this double-clicked as a person double-clicks it: its title is renamed.
    var terminalRowDoubleClick: String?
    /// The side panel's row of this Mac's terminal titled this right-clicked as a person right-clicks it: its menu opens.
    var terminalRowRightClick: String?
    /// The side panel's row of this Mac's terminal titled `[0]` offers exactly the custom actions named `[1...]` to VoiceOver, in
    /// any order, within `seconds` (5 by default).
    var terminalRowOffers: [String]?
    /// The menu bar's Window item titled `[0]` (in it or a submenu of it) validated as AppKit validates it before it shows: `[1]`
    /// "on", or "off" saying the tooltip `[2]`.
    var windowMenuItem: [String]?
    /// The Terminals place's side panel lists terminals of these titles, in order, within `seconds` (10 by default).
    var terminalRows: [String]?
    /// Terminals' side panel lists Cloud sessions of these titles, in order across their computers, within `seconds` (10 by default).
    var cloudRows: [String]?
    /// Terminals' side panel heads these Cloud sandboxes, in order, within `seconds` (10 by default): each by its words and, after
    /// `: `, how it stands where it says so ("# app › Fix the flaky upload test: Kept · Stopped").
    var cloudHeads: [String]?
    /// `[thread, words]`: under the head of thread `thread`'s sandbox Terminals' side panel says `words`, why the last thing asked of
    /// it did not take, "" for nothing, within `seconds` (10 by default).
    var cloudRefusal: [String]?
    /// New workspace says each of these facts within `seconds` (5 by default): "Create on" or "Create off", "Creating", "title <title>",
    /// "channel <name>", "template <title>" and "host <title>" where it asks for them, "says <words>" for why it was refused, "asks
    /// <title>" while the question of leaving it is up; "closed" once it is not up.
    var newWorkspaceIs: [String]?
    /// This typed into New workspace's title, which holds the keys as the sheet comes.
    var newWorkspaceType: String?
    /// The button of this title on New workspace pressed, or on the question of leaving it while that is up; or, by its field's
    /// words ("Template"), the field's menu opened.
    var newWorkspaceClick: String?
    /// The glyphs of the Terminals place's rows of this Mac's terminals, in order, within `seconds` (10 by default): each the family of
    /// what runs in it (`ProgramMark.Family`, "shell", "claudeCode", …), "ended" for one that ended.
    var terminalMarks: [String]?
    /// The glyphs of Terminals' side panel's Cloud rows, in order across their computers, as ``terminalMarks``.
    var cloudMarks: [String]?
    /// `[title, said]`: Terminals' side panel's row of this Mac's terminal titled `title` says `said` at its end because its
    /// terminal wants the person ("Asked a question", a notification's title), "" while it does not, within `seconds` (10 by
    /// default); where the window holds the row, VoiceOver's value of it says the same.
    var terminalWants: [String]?
    /// `[session, said]`: as ``terminalWants``, of the Cloud row of the session named `session`.
    var cloudWants: [String]?
    /// The rail's Terminals says this count of terminals that want the person within `seconds` (10 by default); "" for none.
    var terminalsRail: String?
    /// `[session, text, said]`: the drive's runner prints `text` (a bell, a notification, a program status report) on the Cloud
    /// session named `session`, again until its row says `said` at its end, within `seconds` (10 by default).
    var doorAsks: [String]?
    /// `[sound, notices]`, each "on" or "off": what a terminal that wants the person does on this Mac, as the Account page's two
    /// settings stand, within `seconds` (5 by default).
    var terminalAlerts: [String]?
    /// The Terminals place says this title in a terminal's place (none open, or the host out of reach), "" for nothing, within
    /// `seconds` (10 by default).
    var terminalsSaying: String?
    /// These recorded frames written to the channels' stream, once one is open.
    var streamFrames: [StreamFrame]?
    /// The channels' stream ends, as a dropped network ends it.
    var streamEnds: Bool?
    /// The Channels sidebar's rows say these names, ", unread" after one with something unread.
    var channelsSidebar: [String]?
    /// The chosen channel's threads, nested under it in Home's side panel, say these (``ChannelsPanelModel/said(of:)``) within
    /// `seconds`.
    var threadsSay: [String]?
    /// The chosen channel's header says this of the connection, "" for nothing.
    var channelHeaderSays: String?
    /// Under the chosen channel's thread row of the first title, Home's side panel says the rest, its sub-threads' lines
    /// (``ChannelsPanelModel/said(under:)``), none while they are put away, within `seconds`.
    var subThreadsSay: [String]?
    /// The chosen channel's thread row of the first title says it has as many sub-threads as the second ("2"), "0" for none,
    /// within `seconds`.
    var subThreadCount: [String]?
    /// The chosen channel's thread row of this title in Home's side panel, or its row that shows more, pressed.
    var chooseThread: String?
    /// Home's side panel's row of this name clicked, Home clicked on the rail first where another destination shows: the section
    /// shows that channel.
    var chooseChannel: String?
    /// The channel of this id holds no thread from now on, as the goldens desk answers it.
    var channelEmpty: String?
    /// Each of these routes was asked so many times in all, within `seconds`.
    var channelsAsked: [String: Int]?
    /// The Channels section laid out right to left, or left to right again.
    var channelsRightToLeft: Bool?
    /// From now on a route is answered by a recorded example of the wire.
    var wireAnswers: WireAnswer?
    /// The open thread says these, line by line (``ThreadPane/said``), within `seconds`.
    var threadSays: [String]?
    /// The newest button of this title in the thread pane pressed, or "steps" its folded work's line clicked.
    var threadClick: String?
    /// The thread pane's composer takes the keys.
    var threadFocus: Bool?
    /// The keys taken from every view, then a click in the middle of the thread pane's composer's field as a person makes it: the
    /// field holds the keys.
    var threadClickComposer: Bool?
    /// The server ends the sign-in the channels' store asks under: their calls are refused from now on.
    var channelsSessionEnds: Bool?
    /// So many of the channels' commands (a post, a new thread, an answer, a stop, a read mark) were asked since their session ended,
    /// counted once the main actor has run 200 turns, so a command a step set going has reached the desk.
    var channelsWritten: Int?
    /// The thread pane says, or no longer says, in a banner over its rows that its read failed.
    var threadWarns: Bool?
    /// New Channel's name field clicked and this typed into it, in place of what it held.
    var newChannelType: String?
    /// The button of this title on New Channel pressed.
    var newChannelClick: String?
    /// New Channel says each of these facts within `seconds`: "Create on" or "Create off", "Creating", "the name <name>", "the name
    /// off", "says <words>" for what is said under the name, "help <words>"; "closed" once it is not up.
    var newChannelIs: [String]?
    /// The channel's members button clicked and Add People, the last row of the list it opens, clicked: its sheet is up.
    var addPeopleOpen: Bool?
    /// Add People's filter clicked and this typed into it, in place of what it held.
    var addPeopleType: String?
    /// The button of this title on Add People pressed: Add, Cancel, or Try Again in its list's place.
    var addPeopleClick: String?
    /// Add People says each of these facts within `seconds`: "Add on" or "Add off", "Adding", "the filter <words>", "the filter
    /// off", "reading", "lists <names, in order>", "chosen <name>", "states <words>" for what its list's place says in place of
    /// rows, "says <words>" for what is said under the filter, "help <words>"; "closed" once it is not up.
    var addPeopleIs: [String]?
    /// The channel's members button counts so many people.
    var membersSay: String?
    /// The members' list opened by a click, then let go of without one: `hidden`, what holds its header hidden, or
    /// `removed`, its header taken out of its place; the list is closed, and the section as it was.
    var membersListLetGo: String?
    /// The open thread's `terminal` or `files` button clicked in its header: the pane beside the conversation opens on it, or
    /// closes where it is open.
    var threadOpens: String?
    /// The tab of the pane beside the conversation clicked: `terminal` or `files`.
    var threadTab: String?
    /// The pane beside the conversation closed by a press of its header's `close`, or `back` where it took the conversation's place.
    var threadSideClose: String?
    /// The pane beside the conversation is this within `seconds`: `closed`, or where it stands and what it holds (`beside
    /// terminal`, `in place files`).
    var threadSideIs: String?
    /// The header of the pane beside the conversation says these words after its tabs within `seconds`, and what they mean on
    /// hover after " / " ("v2 · v3 is current / This thread’s sandbox was made from v2. …"); "" for none.
    var threadSideSays: String?
    /// The open thread's header's buttons say these, in order (``Driver/buttons(_:)``), within `seconds`.
    var threadButtons: [String]?
    /// The window made exactly as wide as the section needs for the thread to hold its Terminal and Files beside its conversation,
    /// the threads at their least, at the screen's leading edge and past its trailing one where the screen is narrower (the VM's and
    /// a hosted runner's are 1024 pt): AppKit holds a window to its screen only up and down, and the drive's clicks and keys are
    /// the app's own events at points of the window, so none needs the screen under them. The step fails, with the widths the
    /// columns take and the section's width it needs, where the thread is still too narrow.
    var channelsWide: Bool?
    /// View's items for the thread's parts in the live menu bar say these within `seconds` (``Driver/viewItems(_:)``).
    var viewItems: [String]?
    /// The live menu bar holds one item for each of ⌥⌘T and ⌥⌘F, the thread's parts', and no toolbar item AppKit may add.
    var chordsOnce: Bool?
    /// The thread pane says this in place of its part (``ThreadPane/stated``), "" for nothing.
    var threadStated: String?
    /// The thread pane's composer says this on the line above it (``ThreadPane/composerLine``), "" for nothing.
    var threadComposerSays: String?
    /// The thread's terminal attached to its session on the runner, which then prints this: the terminal shows it.
    var threadTerminalPrints: String?
    /// The window's first responder is the thread's `composer`, its `terminal` (or a view in it), or `neither`, within `seconds`.
    var threadKeys: String?
    /// The bytes typed into the thread's terminal session, which the runner's door kept, are these within `seconds` ("" for none).
    var threadTerminalTyped: String?
    /// The open thread's draft, what is typed in its composer, ends with this within `seconds`.
    var threadDraftHolds: String?
    /// The open thread's draft is exactly this ("" for none).
    var threadDraftIs: String?
    /// The open thread's composer is as each of these facts says within `seconds` (``ThreadPane/composerFacts``): "row shown" or
    /// "row hidden" for its formatting row; a format's name and "on" or "off" ("Bold on"); "caret in sight" or "caret out of sight"; "words <its words, no style>"; "lines
    /// <what each line is>" ("lines bullet, bullet, paragraph"); "text <its Markdown>"; "placeholder <what it says while empty>".
    var composerIs: [String]?
    /// The composer's `@` list offers exactly these, by name and in order, within `seconds` (``ThreadPane/mentionList``); [] while
    /// no list shows.
    var composerLists: [String]?
    /// The composer's button of this name clicked as a person clicks it: "@", "Aa", or a format of its row ("Bold").
    var composerClick: String?
    /// This typed into the field of Link's sheet, in place of what it held.
    var composerLinkType: String?
    /// The newest message posted to a thread carried exactly this text, within `seconds`.
    var channelsPosted: String?
    /// The newest message posted to a thread carried exactly these, a fact for each key of its body, within `seconds`
    /// (``GoldenDesk/sent(to:)``): "client_id" (its value is the app's own), "text <its Markdown>", "when <now or
    /// after_this_step>", "mentions <the ids it names, in order>"; a key the app should not send fails it.
    var channelsPostedIs: [String]?
    /// The newest thread started carried exactly these, as ``channelsPostedIs`` says a post's: "client_id", "text <its Markdown>",
    /// "title <its title>", "mentions <the ids it names, in order>"; an `agent` key, or any other, fails it.
    var channelsStartedIs: [String]?
    /// The thread's terminal shows this, attached once in all.
    var threadTerminalShows: String?
    /// The Terminal drawer header's session button clicked opens its session menu, whose rows say these, each by what it runs
    /// without its age, "✓" after the one shown and its note after that ("Shell ✓", "New terminal"); the menu then closed.
    var threadSessionsMenu: [String]?
    /// The chosen channel's view chosen on its header's switch: `threads`, `board` or `environment`.
    var channelPart: String?
    /// The Environment page says each of these lines (``EnvironmentView/said``), within `seconds`.
    var environmentSays: [String]?
    /// Change Environment's field named as New Project's are (`url N`, `path N`, `cores`, `memory`, `disk`) clicked and the second
    /// typed into it, in place of what it held.
    var environmentSheetType: [String]?
    /// The button or link of this title on Change Environment pressed, or the size of this name clicked.
    var environmentSheetClick: String?
    /// Change Environment says each of these facts within `seconds`: its title, "<primary> on" or "<primary> off", the size, `url N
    /// <address>`, `path N <folder>`, `path N refused <words>`, "warning <title>" or "refused <title>" over the foot, "Start Over
    /// offered", "Saving" or "Setting Up"; "closed" once it is not up.
    var environmentSheetIs: [String]?
    /// The button of this title in the Environment pressed where it stands, scrolled into view first: the Template section's
    /// action, its build card's Build Again, the edit session's Save, Discard and Start, or what it offers in its terminal's place.
    var templateClick: String?
    /// The Environment's default agent's button clicked where it stands, scrolled into view first, opens its menu, whose rows say
    /// these within `seconds`, "✓" after the one it is ("None ✓", "Claude Code"); the menu stays open.
    var defaultAgentMenu: [String]?
    /// The row of this title in the default agent's open menu clicked.
    var defaultAgentChoose: String?
    /// The Environment page scrolled back to its top, as a person scrolls back from its foot.
    var environmentTop: Bool?
    /// The template's sheet now asking (Save Template, Discard, Take Over) says each of these facts within `seconds`: "open", its
    /// title, "<confirm> on" or "<confirm> off", its word in flight, "refused <words>", "help <words>"; "closed" once none is up.
    var templateSheetIs: [String]?
    /// Save Template's note clicked and this typed into it, in place of what it held.
    var templateSheetType: String?
    /// The button of this title on the template's sheet pressed; the sheet may stay.
    var templateSheetClick: String?
    /// The template's terminal attached to its session on the runner, which then prints this: the terminal shows it.
    var templateTerminalPrints: String?
    /// The bytes typed into the template's terminal session, which the runner's door kept, are these within `seconds`.
    var templateTerminalTyped: String?
    /// The window's first responder is in the template's `terminal`, or `elsewhere`, within `seconds`.
    var templateKeys: String?
    /// The template's terminal is `open`, `none`, or says this title in its place, within `seconds`.
    var templateTerminalIs: String?
    /// The board says these, column by column (``BoardView/said``), within `seconds`.
    var boardSays: [String]?
    /// The card of the first title offers the rest in its menu, in order, within `seconds`.
    var cardOffers: [String]?
    /// The card of the first title has the item of the second chosen in its menu, as a click on it chooses it.
    var cardDoes: [String]?
    /// The button of the second title under the card of the first pressed.
    var cardNoteClick: [String]?
    /// The card of this title clicked.
    var chooseCard: String?
    /// The Show More at the foot of the board's column of this name pressed.
    var boardMore: String?
    /// The menu of the card of the first title opened as a person opens it, by the second (`ellipsis`: a click on its ⋯, the
    /// pointer over the card; `right-click`), and its item of the third chosen once AppKit tracks it.
    var cardMenu: [String]?
    /// The open thread's header says this of its task within `seconds`: its stage and claimant, "" off the board.
    var threadTask: String?
    /// The open thread's ⋯ offers these, in order, within `seconds`.
    var threadOffers: [String]?
    /// The open thread's ⋯ menu opened by a click on it, and its item of this title chosen once AppKit tracks it.
    var threadMenu: String?
    /// The rail's Inbox says this count of open items within `seconds`; "" for none.
    var inboxRail: String?
    /// The rail's Inbox pressed, the Inbox and its side panel shown.
    var chooseInbox: Bool?
    /// The Inbox's side panel says these, line by line (``InboxPanelModel/said``), within `seconds`.
    var inboxSays: [String]?
    /// The act of the second title performed on the Inbox's row of the first, as VoiceOver performs it (its menu's items).
    var inboxAct: [String]?
    /// The Inbox's row of the first title offers the rest as VoiceOver finds them (its menu's items, in whatever order SwiftUI
    /// lists them), within `seconds`.
    var inboxOffers: [String]?
    /// The Inbox's row of this title pressed, and its thread shown in the main surface, the Inbox still chosen.
    var chooseInboxItem: String?
    /// Whether the store holds the person's inbox open, within `seconds`.
    var inboxHeld: Bool?
    /// The thread open in the Channels section is the one of this title, read, within `seconds`.
    var threadOpen: String?
    /// The rows of the agents queued behind the open thread's turn say these, over its composer, within `seconds`: a row's words,
    /// then after `: ` what it offers (a button under way by its word for that), then after ` — ` what failed of it; none while
    /// no row shows.
    var threadQueueSays: [String]?
    /// The open thread's messages that say they are comments after their author's name are these, by their words, within
    /// `seconds`.
    var threadCommentsAre: [String]?
    /// One of the open thread's messages is drawn as these words (a mention as its member's name), within `seconds`.
    var threadDraws: String?
    /// The open thread's members button says the first of these, its count, and pressed, its menu lists the rest in order within
    /// `seconds`: a head as `head <words>`, a row as its words and, after `: `, what is said after them.
    var threadMembersSay: [String]?

    /// A route and the recorded example of `folder` (`wire` by default) that answers it from now on: a page of messages only up to
    /// message `upTo`, numbers of its body given anew (`fields`, as a thread's `last_read_seq` and `activity` the server would say
    /// later), its `Seq` as `seq`, where these are set.
    struct WireAnswer: Decodable {
        var route: String
        var name: String
        var folder: String?
        var upTo: Int?
        var fields: [String: Int]?
        /// Words of the answer given anew, by their path, its keys and its lists' places joined by dots (`error.message`,
        /// `candidates.0.name`).
        var texts: [String: String]?
        /// Values of the answer given anew, any JSON, by their path as `texts`' (`may.template`): a key is added where its
        /// object holds none.
        var values: [String: JSONValue]?
        /// The whole body, in place of the example's: for an answer no example of the wire records, as the server shapes it.
        var body: JSONValue?
        /// Lists of the answer, by their path, that hold their first item so many times over, before `fields`, `texts` and
        /// `values` give each its own: a page of two threads from a recorded page of one.
        var repeats: [String: Int]?
        var seq: Int?
    }
}
