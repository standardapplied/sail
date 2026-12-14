import Foundation
import SailAPI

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
    /// The window band's place line says these parts, outermost first ("# app", "Launch checklist"), within `seconds` (5 by
    /// default).
    var place: [String]?
    /// The band's control of this name (`sidebar`, `back`, `forward`, `place`) clicked with real mouse events.
    var bandClick: String?
    /// Whether the band's Back and Forward are on, `[back, forward]`, within `seconds` (5 by default).
    var canGo: [Bool]?
    /// Whether the band's place line is the jump field, within `seconds` (5 by default).
    var jumpOpen: Bool?
    /// The jump field's rows start with these titles, in order, within `seconds` (5 by default).
    var jumpLists: [String]?
    /// The jump field's rows include these titles, in any order, within `seconds` (5 by default).
    var jumpHas: [String]?
    /// The jump field's row of this title clicked with real mouse events.
    var jumpChoose: String?
    /// The jump field's list shows hung under the place line and as wide, where the line stands now, within `seconds` (5 by default).
    var jumpUnderLine: Bool?
    /// The rail's item of this name clicked with real mouse events.
    var railClick: String?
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
    /// (the Channels section's threads list) or `window` (no view).
    var keysWith: String?
    /// The text holding the keys (a field's editor, a message, the file viewer) has exactly this selected.
    var selected: String?
    /// Marked texts set in order through the input client, then `commit` inserted.
    var compose: [String]?
    var commit: String?
    /// A click at a cell `[column, row]`, `clicks` times, with Shift when `shift`.
    var click: [Int]?
    var clicks: Int?
    var shift: Bool?
    /// A drag from one cell to another, `[[column, row], [column, row]]`.
    var drag: [[Int]]?
    /// Wheel lines, up negative.
    var scroll: Int?
    /// The window's content size in points, `[width, height]`.
    var resize: [Double]?
    /// "bigger", "smaller" or "reset".
    var font: String?
    /// ⌘C, then the pasteboard must hold exactly `pasteboard` when given.
    var copy: Bool?
    var pasteboard: String?
    /// `paste` put on the pasteboard, then ⌘V; `confirm` answers a confirmation sheet.
    var paste: String?
    var confirm: Bool?
    /// The drawable count from now on, 2 or 3.
    var drawables: Int?
    /// Waits until a visible line, trimmed, equals `line` (and the line above it equals `after`,
    /// when given), the top line equals `top`, a line is the grid's column count (`gridColumns`),
    /// the screen contains `text`, or the banner contains `banner`, within `seconds` (10 by
    /// default).
    var line: String?
    var after: String?
    var top: String?
    var gridColumns: Bool?
    var text: String?
    var banner: String?
    /// The workbench's own banner says this, as a closed tab's session going on elsewhere is said.
    var workbenchSays: String?
    /// The focused pane's banner no longer says this, within `seconds` (15 by default).
    var bannerGone: String?
    var seconds: Double?
    /// The visible text stays what it was when the step began while output reaches the screen,
    /// waited for at most `seconds`.
    var still: Bool?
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
    /// The host holds, live, no This Mac session that no pane holds (``Driver/heldAtHost(within:)``).
    var heldAtHost: Bool?
    /// Says what the system reports of this process now (``MachineState``) and fails unless it was
    /// launched as a person's Sail is: a foreground application whose parent is launchd and whose
    /// main thread is user-interactive.
    var machineState: Bool?
    /// Kills the host the preview started, as a crash would.
    var killHost: Bool?
    /// Makes the flood's bytes, once, at ``Driver/floodFiles``.
    var floodFile: Bool?
    /// Stops this Mac's host (true) so nothing it is sent is answered, or lets it go on (false).
    var pauseHost: Bool?
    /// Waits until the session is attached; false, until it is not.
    var attached: Bool?
    /// The view's font size must be this many points.
    var fontPoints: Double?
    /// The rail's item to select: "workspaces", "sessions" or "account" (through the user menu).
    var select: String?
    /// The control plane's address, typed into the welcome's field (Change pressed first when
    /// another screen shows).
    var address: String?
    /// Continue pressed, then waits until it ended.
    var proceed: Bool?
    /// The chip's Change pressed: the welcome's field must hold the control plane, selected.
    var change: Bool?
    /// Typed into the welcome's ticket field (Enroll with a Ticket pressed first on Welcome back),
    /// and nothing pressed: a made-up ticket the goldens answer, never one the server minted.
    var typeTicket: String?
    /// The welcome's primary says this "-ing" word while an action is under way, within `seconds`.
    var welcomeBusy: String?
    /// The rail reads Workspaces, Sessions, Account, top to bottom, with this item chosen.
    var rail: String?
    /// The welcome in a state as the page draws it, for its frames: "welcome", "connecting",
    /// "unreachable", "enroll", "creating", "signing-after-enrolling", "ticket-refused", "back",
    /// "signing-in", "cancelled", "ended"; and two the page does not draw, Touch ID cancelled on
    /// Enroll and after enrolling, "cancelled-creating" and "cancelled-after-enrolling"; "none" puts
    /// back what this Mac's memory chooses.
    var welcomeShows: String?
    /// What the software passkey answers from now on: "credential", "none" or "cancel".
    var passkey: String?
    /// Enrolls with the ticket the environment variable of this name holds (Enroll with a Ticket
    /// pressed first on Welcome back), which signs in after it, then waits until it ended.
    var enroll: String?
    /// Signs in (Welcome back's primary, or Enroll's link), or out, then waits until it ended.
    var signIn: Bool?
    var signOut: Bool?
    /// The Account pane shows a sign-in of the drive's own, for its frames: "long" (the longest
    /// handle, a long name, a long control plane, confirmed), "long-unconfirmed" (the same, not yet
    /// confirmed: the control plane out of reach), or "none".
    var accountShows: String?
    /// On the Account view's row titled `[1]` in its `[0]` group ("passkeys" or "keys"): "hover"
    /// (the pointer held over it), a button's title on it (Add Key, Replace), or "⋯ <item>" (its
    /// menu's item chosen).
    var accountRow: [String]?
    /// The Account view shows these words, whatever is under way (a check held in mid-air).
    var accountSays: String?
    /// How you work's segment saying these words clicked, once it takes a choice; done once the
    /// save ended, kept or refused.
    var howYouWork: String?
    /// How you work's group scrolled into sight whole, with the page's foot under it.
    var howYouWorkInSight: Bool?
    /// From now on a sign-in ends this many days from now: the recorded sign-in's answer with its
    /// `expires_at` moved.
    var sessionEndsIn: Double?
    /// The Account view laid out right to left, or left to right again.
    var accountRightToLeft: Bool?
    /// The window as the frames name it, in both looks, at 1024 × 800 then at its least frame, then
    /// as it was.
    var accountShot: String?
    /// The user menu opened from the rail's user button: "click", a click on the button as a
    /// person makes it (again, it closes the menu), or "keys", the button given the keys and Space
    /// pressed (the kit runs, which turn Keyboard Navigation on).
    var menu: String?
    /// A click as a person makes it on the open user menu's item or Appearance segment of this
    /// title, or "outside" (on the card's middle); the step waits for what it did: the look drawn
    /// for an Appearance, the sign-out ended for Sign Out.
    var menuClick: String?
    /// The user menu says exactly this (``Driver/menuSaid``), within `seconds` (2 by default).
    var menuSays: String?
    /// Waits until what is shown (the welcome signed out, else the Account pane) contains this, or,
    /// with `exactly`, equals these lines.
    var pane: String?
    var exactly: [String]?
    /// Runs the bundled `sail` with these words, `{credential}` the software passkey's newest
    /// credential; it must succeed.
    var sail: [String]?
    /// Tells the app it became active, as a click on its window does.
    var activate: Bool?
    /// The software passkey was asked for this many ceremonies since the drive started.
    var asked: Int?
    /// The Keychain item of the control plane reached: "kept", with item 3's attributes, or "gone".
    var keychain: String?
    /// The welcome's primary drawn: its fill terracotta and its label `onAccent`.
    var accent: Bool?
    /// The window's title bar: transparent, the platform's buttons, the rail and the pane under it.
    var titleBar: Bool?
    /// With `shot`: the selected tab's join to the card is read in each look's shot (``Driver/joinSeen(in:)``).
    var joined: Bool?
    /// Searches everywhere a token could be left for the session token and for `sess_`.
    var sweep: Bool?
    /// The step runs only on a signed build, or only on an unsigned one; skipped otherwise.
    var signed: Bool?
    /// The workbench must come to this within `seconds` (5 by default).
    var arrangement: Expected?
    /// A click at the middle of the selected tab's pane at this place in reading order.
    var clickPane: Int?
    /// The selected tab's divider at this index dragged `by` points in `moves` moves `interval` ms
    /// apart; the panes must follow each move.
    var dragDivider: Int?
    var by: Double?
    var moves: Int?
    /// The tab at the first index dragged to the middle of the tab at the second.
    var dragTab: [Int]?
    /// The tab at this index double-clicked, `rename` typed into its field, then `renameWith`
    /// pressed ("enter" by default, "escape", or "none" to leave the field open).
    var renameTab: Int?
    var rename: String?
    var renameWith: String?
    /// A tab's name is being edited with the keys in its field (true), or no field is open (false),
    /// within 2 s.
    var renaming: Bool?
    /// The sheet on the window answered with its button of this title, the sheet saying `asking`
    /// when given; "none": no sheet asks within a second.
    var sheet: String?
    var asking: String?
    /// The sheet on the window says these words, within `seconds` (5 by default), answered by none.
    var sheetShows: String?
    /// The workspaces run's control plane answers this route (`["POST /v1/terminal/tickets",
    /// "refusal-forbidden-not-assignee"]`) as that golden from now on, held this many seconds when
    /// a third is given.
    var golden: [String]?
    /// The Workspaces section says this, within `seconds` (10 by default), no call under way.
    var workspaces: String?
    /// The project page's rows of these names draw these state words, read from the rows as drawn,
    /// within `seconds` (10 by default): "" for one that draws none (running), else "Stopped",
    /// "Error" and the like (`[["dock", ""], ["pier", "Stopped"]]`).
    var statesDrawn: [[String]]?
    /// The controls' gallery sheet of this name ("button", "field", "keycap", "spinner") shot in
    /// every state and look, cut into `<control>-<state>-<look>.png`.
    var kit: String?
    /// The projects listed from now on, each its name and its template's state ("missing").
    var projects: [[String]]?
    /// harbor's workspaces listed from now on as this many made-up rows, half the person's and
    /// half another's, through every state.
    var rows: Int?
    /// This project's workspaces listed from now on as none.
    var noRows: String?
    /// `[project, golden, step, by]`: this project's template read from now on as that golden, its
    /// build at that step, started by that person 4:18 ago (and stopped 13 s ago, when it stopped).
    var templateRead: [String]?
    /// harbor's three workspaces listed from now on with one more, the person's, of this name.
    var takenName: String?
    /// A scroll-wheel turn over `["list" | "panel", fraction]`: the Workspaces list or the left
    /// panel scrolled that fraction of the way down, as a person's trackpad does.
    var scrollTo: [String]?
    /// Every sidebar row on screen still holds the content its item gave it: none gone blank.
    var panelRowsWhole: Bool?
    /// The Workspaces list's ("list") or the panel's ("panel") scroll thumb dragged down by a real
    /// mouse-down, drag and mouse-up through the window; it passes when the thumb was drawn dragged
    /// and the list moved.
    var dragThumb: String?
    /// `[row, item]`: the Workspaces row's ⋯ menu opened by a real click, and its item of this
    /// title chosen while the menu is open (AppKit's own `performActionForItem`: a posted event does
    /// not reach a menu while AppKit tracks it).
    var menuItem: [String]?
    /// `[project, row]`: that Workspaces row's ⋯ pressed while its session count is answered: its
    /// sessions held and asked again as the Workspaces page shows, the row chosen, the mouse-down on
    /// its ⋯, the count answered and drawn, and only then the mouse-up; the press must open that
    /// row's own menu: Copy Name chosen from it, the pasteboard must hold the row's name.
    var menuAsCounted: [String]?
    /// The focused pane says ending it may end a program (true: the cursor has left the shell's
    /// marked prompt, as a command it runs moves it), within `seconds` (10 by default): a close sent
    /// before the shell has answered a command's Return finds the cursor still at the prompt.
    var mayEndAProgram: Bool?
    /// `[name, "stopped" | "gone" | "owner:<handle>"]`: harbor's list from now on as it is answered
    /// now, that row stopped, left out, or another's ("owner:removed", an owner no longer active), as
    /// the runner lists it after a stop, a delete or a change of hands.
    var relistAs: [String]?
    /// A plain delete of that harbor workspace refused as holding work, in the server's sentence
    /// naming it.
    var refuseDelete: String?
    /// This route's answers are held, from now on, until `releaseAnswers` names it.
    var holdAnswers: String?
    /// The answers held for this route are given now, and its later ones at once.
    var releaseAnswers: String?
    /// `[words, never]`: the pane comes to say `words` within `seconds` (10 by default) and never says
    /// `never` meanwhile, the pane read every 10 ms.
    var saysWithoutFirst: [String]?
    /// How many Delete Anyway questions wait behind the sheet open, within `seconds` (10 by default).
    var questionsWaiting: Int?
    /// `[route, words]`: the control plane has answered `route` while the sheet still says `words`,
    /// within `seconds` (10 by default); not shown when the sheet changed first or the answer never came.
    var answeredWhileSheetShows: [String]?
    /// Every delete the control plane was asked, in order, is exactly these routes, within `seconds`
    /// (5 by default) for the last of them to come.
    var deletesAsked: [String]?
    /// The button of this title on the sheet now asking, clicked with real mouse events through the
    /// sheet's own window.
    var sheetClick: String?
    /// ⌃⌘S pressed (View ▸ Show Sidebar), and whether the panel is then shown (over the content)
    /// or hidden again, within `seconds` (5 by default).
    var showSidebar: Bool?
    /// The Workspaces section shows its skeleton bars (true) or none (false), within `seconds` (5 by
    /// default).
    var skeletons: Bool?
    /// The Workspaces row of this name selected and Open pressed: a tab on the runner.
    var open: String?
    /// `[row, titles…]`: the Workspaces row of this name, clicked, shows exactly these buttons, in
    /// order ("Open", "New Session", "More"), within `seconds` (5 by default).
    var rowShows: [String]?
    /// `[row, title]`: that row's button of this title (its + is "New Session") clicked with a real
    /// mouse-down and mouse-up through the window.
    var clickRowButton: [String]?
    /// The New Session panel is open and says these words among its own, in this order, within
    /// `seconds` (5 by default).
    var newSessionSays: [String]?
    /// The New Session panel says these words in this order while the press that opened it is
    /// still under way, an answer it waits on held (`holdAnswers`), within `seconds` (5 by default).
    var newSessionSaysMeanwhile: [String]?
    /// The panel's chosen row is the one of this name.
    var newSessionChosen: String?
    /// `[title, "on" | "off"]`: the panel's primary is titled so and offered or not; with a third,
    /// "holds the keys", it is drawn holding them.
    var newSessionPrimary: [String]?
    /// The panel shows no primary.
    var newSessionNoPrimary: Bool?
    /// The panel's box, as the window server placed it, stands in what shows of the page less 8 pt,
    /// its chosen row whole in view.
    var newSessionInPage: Bool?
    /// The panel's rows are exactly these, by name, in order.
    var newSessionRows: [String]?
    /// The panel says the chosen mode's words in the warning tone, after the warning mark; "" for
    /// none said so.
    var newSessionWarns: String?
    /// The pointer held over the panel's row of this name, through redraws and changes of look,
    /// until the row is hovered within `seconds`; "" gives the pointer back.
    var newSessionHover: String?
    /// A key put on the pasteboard, then ⌘V into the Store a Key sheet's field. The drive
    /// keeps it for the sweep to search for (a blank one is no key, and is found in any file), and
    /// says only its length.
    var pasteLogin: String?
    /// The Store a Key sheet is up saying these words, in this order, within `seconds`.
    var loginSheetSays: [String]?
    /// The Store a Key sheet is as these facts say, within `seconds`: "closed", "Store on", "Store
    /// off", "Storing", "the field empty", "the field filled", "dots only", "the keys in the field",
    /// "no name asked", "the name <name>", "naming", "no key field", "the keys in the name", "the panel open behind", "refused: <sentence>", "the
    /// name refused: <sentence>", "help: <the help line>", "over the panel" (the window server orders
    /// the sheet in front of it), "no suggestion window is showing" (none, AutoFill's included, in
    /// front of the sheet and over it; claimed by the steps after a shot, once a suggestion has had
    /// the time to show, and never for a sheet the window server does not list).
    var loginSheetIs: [String]?
    /// The button or link of this title in the Store a Key sheet, clicked with real mouse events;
    /// the sheet stays.
    var loginSheetClick: String?
    /// The pasteboard holds exactly this ("" for nothing), within `seconds`.
    var pasteboardHolds: String?
    /// This put on the pasteboard, as a copy in another app does.
    var setPasteboard: String?
    /// The panel's row, button or link of this title clicked with real mouse events through the
    /// panel's own window.
    var newSessionClick: String?
    /// The panel is open (true) or closed (false), within `seconds` (5 by default).
    var newSessionOpen: Bool?
    /// The panel's words of this text clicked with real mouse events through the panel's own
    /// window: the mouse-down is handled before the click returns, so they are read at once, having
    /// taken no editor and no keys, and kept their ink and shape.
    var newSessionClickWords: String?
    /// ⌘M pressed with the panel open, and the mode of this label chosen from the menu it opens,
    /// while AppKit tracks it.
    var newSessionMode: String?
    /// The panel's mode menu shot open over it, the whole screen, in both looks.
    var newSessionModesShot: String?
    /// ⇥ then Space pressed with the panel open, Sign in's ring drawn between them, and the item of
    /// this title chosen from the menu Space opens, while AppKit tracks it.
    var newSessionSignIn: String?
    /// The panel's Sign in menu shot open over it, the whole screen, in both looks.
    var newSessionSignInShot: String?
    /// From now on dock's agents are the golden's with harnesses no Claude Code or Codex word names,
    /// made up here: the app draws their rows, sign-ins, keys and warnings from the server alone.
    var agentsMadeUp: MadeUpAgents?
    /// `[text, address]`: ⌘-click on this text where the workspace terminal focused shows it opens
    /// this web address in the browser, and nothing else.
    var urlCommandClick: [String]?
    /// `[text, shot]`: ⌘ held over this text where the workspace terminal focused shows it, its
    /// card saying nothing over the address, underlines the web address there on every row it wraps
    /// over, shot in both looks under this name; then the pointer moves on without ⌘ and the
    /// underline goes.
    var urlCommandHover: [String]?
    /// `[harness, mode, "stored" | "inside"]`: the focused tab's session was asked of the runner's
    /// door naming exactly this agent, and no command.
    var doorCreated: [String]?
    /// `[shot, "newSession" | "userMenu"]`: in that shot's two looks, the floating box shown casts
    /// its shadow whole: its window's edges, where they lie on the window's content, show no step.
    var shadowWhole: [String]?
    /// The runner's door holds every `Create` from now on (true), as a workspace still starting, or
    /// lets those held go on (false).
    var doorHoldsCreates: Bool?
    /// `[code, sentence]`: the runner's door refuses every `Create` from now on, in the host's words;
    /// `[]` makes them again.
    var doorRefusesCreates: [String]?
    /// ⌘M pressed with the panel open and its mode menu put away unchosen, as Escape puts it away:
    /// the panel stays open, its mode as it was.
    var newSessionModesDismissed: Bool?
    /// Return pressed twice at once with the panel open: the panel closes and exactly one tab, the
    /// agent's of this title, opens, the second Return reaching no Open, within `seconds` (5 by default).
    var newSessionStartTwice: String?
    /// ⌘M with the panel open, then a real Escape posted while AppKit tracks the mode menu: the menu
    /// goes, the panel stays open with its mode as it was; a second Escape closes the panel.
    var newSessionModesEscape: Bool?
    /// The Workspaces section laid out right to left (true), as a right-to-left Mac lays it out,
    /// or left to right again (false).
    var workspacesRightToLeft: Bool?
    /// `[field, text]`: the New project sheet's field ("name", "url N", "path N" from 1, "cores",
    /// "memory", "disk") clicked, its text selected and `text` typed one key at a time.
    var projectSheetType: [String]?
    /// The New project sheet's button or link of this title, size of this name, or agent's check of
    /// this harness clicked with a real mouse-down and mouse-up through the sheet's window.
    var projectSheetClick: String?
    /// The New project sheet reads as these facts among its own ("open", "Create on", "path 1
    /// harbor-api", "name refused …", "nothing over the foot", "inside the window"), or "closed",
    /// within `seconds` (5 by default).
    var projectSheetIs: [String]?
    /// Return pressed twice at once in the New project sheet, which then goes within `seconds`.
    var projectSheetReturnTwice: Bool?
    /// Create Project is shown somewhere in the Workspaces section (true) or nowhere (false).
    var projectCreateOffered: Bool?
    /// The same session shown again with its `whoami` a viewer's ("viewer"), a member's who may
    /// write ("member") or the golden's ("admin").
    var signedInAs: String?
    /// `[route, golden, from, to]`: from now on `route` is answered as `golden` was, every `from` in
    /// its answer `to`.
    var goldenRenamed: [String]?
    /// `[count, definition, build]`: `count` creates asked in all, the last sending `definition`
    /// (JSON), then the route `build` asked once after it, within `seconds` (10 by default).
    var createAsked: [String]?
    /// The Workspaces row of this name clicked: chosen, with the list holding the keys (its Open
    /// says ⏎), within `seconds` (5 by default).
    var chooseRow: String?
    /// The left panel's project of this name, or this Mac's workspace of this folder ("~",
    /// "~/sail-drive/sail"), clicked once the panel lists it; the section then names it, within
    /// `seconds` (10 by default).
    var chooseProject: String?
    /// The left panel's group heads are these, in order, each its title and its count when it has
    /// one ("127.0.0.1:7979 9"), `{this Mac}` this Mac's name as it reads it, within `seconds` (10
    /// by default).
    var panelHeads: [String]?
    /// `[create | remove | close | open, folder]`: the folder under the home created (with its parents),
    /// removed with what it holds (each folder in it opened again first), closed to its owner (no
    /// permissions), or opened again.
    var localFolder: [String]?
    /// Add Workspace on this Mac's head clicked as a person clicks it, the chooser answered with this
    /// folder ("~/sail-drive/sail") through its seam, never opened; the panel then chooses that
    /// folder's workspace, within `seconds` (10 by default).
    var addWorkspace: String?
    /// The + of the left panel's head, of this title ("Create Project"), clicked as a person clicks
    /// it: the pointer over its head first, where alone it shows.
    var headPlus: String?
    /// The page's ⋯ clicked as a person clicks it and its item of this title chosen once AppKit
    /// tracks the menu.
    var localMenuItem: String?
    /// `[folder, words]`: the panel's row of this Mac's workspace at the folder ("~/sail-drive/sail")
    /// ends in these words, its note or its + in flight under them, within `seconds` (5 by default).
    var localRowSays: [String]?
    /// The group's head reads this name in place of this Mac's, "" this Mac's own again: drawn whole,
    /// or cut at its end where long, within `seconds` (5 by default).
    var macName: String?
    /// `[project, "open" | "shut" | "as it was"]`: the left panel's project made so by a click on its
    /// disclosure where it is not so already, waited on until it is; "as it was" makes it what the
    /// last "open" or "shut" found.
    var panelDisclose: [String]?
    /// The left panel's rows under the control plane's head are these, by name, in order, within
    /// `seconds` (10 by default).
    var panelRows: [String]?
    /// The left panel's row of this id ("harbor/dock") clicked; the page then has that workspace
    /// chosen.
    var panelChoose: String?
    /// The pointer held over the left panel's row of this id ("~/…" a folder of this Mac's) until its
    /// + shows; "" gives the pointer back.
    var panelHover: String?
    /// The + of the left panel's row of this id clicked; New Session then opens. On a row of this
    /// Mac's ("~/sail-drive/sail") a shell opens in its folder at once, Terminals showing its tab.
    var panelPlus: String?
    /// New Session stands in the window less 8 pt, its top never under the top of the left panel's
    /// row of this id (on it where the window has room, else as high as the box needs).
    var newSessionBeside: String?
    /// Workspaces is the signed-in person's at this control plane address from now on, the
    /// requests still going where they went: what its host draws, seen with the goldens' answers;
    /// "" gives it back the sign-in's own.
    var panelHost: String?
    /// The session row of this tab title on the page of this Mac's workspace shown clicked as a
    /// person clicks it: chosen, the list holding the keys, within `seconds` (5 by default).
    var chooseSession: String?
    /// The session row of this tab title on the page of this Mac's workspace shown clicked, then
    /// Return: Terminals shows its tab, within `seconds` (5 by default).
    var openSession: String?
    /// No request the control plane was asked names This Mac, this Mac's host or name, or the folder
    /// of a workspace of this Mac's, in its path or its body.
    var nothingNamesThisMac: Bool?
    /// The window's frame made `[width, height]`, its top left kept: each frame shot at the
    /// design's size.
    var window: [Double]?
    /// The window's frame made the least it takes (`ShellApp.least`), its top left kept.
    var leastWindow: Bool?
    /// The Workspaces page shown, named so ("local", "project"), has its head in the skeleton's
    /// column, where the other page's head stood at the same window width.
    var headInColumn: String?
    /// The Workspaces section no longer says this, within `seconds` (10 by default).
    var notSaid: String?
    /// The button of this title shown in the window clicked with a real mouse-down and mouse-up
    /// ("Create", "Cancel", "Continue").
    var clickButton: String?
    /// Who holds the keys among the open thread's parts, within `seconds`: "tree", "file", "composer", "terminal" or "neither".
    var threadKeysIn: String?
    /// The open thread's Files' toasts each say one of these words, within `seconds`.
    var threadToasts: [String]?
    /// The create row is open (true) or gone (false), within `seconds` (5 by default).
    var createRowOpen: Bool?
    /// The name field holds the keys (true) or does not (false); with `fieldHolds`, it holds that name.
    var keysInField: Bool?
    var fieldHolds: String?
    /// The list holds the keys (true) or does not (false), within `seconds` (5 by default).
    var keysInList: Bool?
    /// The Workspaces section says this while a person's action is under way, within `seconds` (5
    /// by default).
    var whileBusy: String?
    /// The Workspaces row chosen is the one of this name, within `seconds` (10 by default).
    var listChosen: String?
    /// A proxy answers this route ("GET /v1/projects/harbor/workspaces") with a 502 from now on;
    /// empty, no route.
    var proxyFails: String?
    /// This route ("GET /v1/projects") cannot reach the control plane from now on; `proxyFails`
    /// empty clears it.
    var unreachable: String?
    /// True: the server ends the session from now on, every call asked with it refused as the
    /// golden `refusal-invalid-bearer-token`; false: sessions are answered again.
    var endSession: Bool?
    /// The route was asked this many times since the session last ended (`endSession`).
    var askedSinceTheEnd: [String]?
    /// The drive's runner door holds this many sessions, within `seconds` (15 by default): the
    /// host's session list.
    var doorLists: Int?
    /// Someone else holds the focused terminal's write token at the runner's door from now on.
    var doorHoldsWrite: Bool?
    /// Someone else lets go of it.
    var doorReleasesWrite: Bool?
    /// The runner's door holds a session of this name, as one its person opened from another Mac.
    var doorHolds: String?
    /// The person's other Mac takes the focused terminal's keyboard at the runner's door.
    var doorTakesKeyboard: Bool?
    /// The client not the app's that holds the focused terminal's keyboard leaves it, as its person
    /// quitting Sail on the other Mac does.
    var doorHolderLeaves: Bool?
    /// The runner's door ends every session it holds in these words, as a workspace's stop does.
    var doorEnds: String?
    /// The focused terminal's banner button of this title pressed.
    var pressStatus: String?
    /// The drive's runner door's workspace folder (a path under `/home/dev/workspace`, "" the root)
    /// holds these entries from now on, a trailing "/" a folder, its watchers told; with
    /// `filesCount`, that many files `berth-0000.json` on in its place.
    var filesFolder: String?
    var filesEntries: [String]?
    var filesCount: Int?
    /// A listing of this folder is refused as not permitted, in the workspace's words.
    var filesRefuse: String?
    /// The files panel shows this many rows, within `seconds` (10 by default).
    var filesRows: Int?
    /// The files panel's line says words starting with this ("" no line), within `seconds`.
    var filesSays: String?
    /// With `filesSays`: the line's words do not end with this.
    var filesSaysNot: String?
    /// With `filesSays`: the line's words end with this.
    var filesSaysEnding: String?
    /// The files connection is closed and admitted again within `seconds` of the step's start (10 by
    /// default).
    var filesReconnects: Bool?
    /// The entry of this name is marked new, within `seconds`.
    var filesNew: String?
    /// The files panel's row of this name clicked as a person clicks it.
    var filesClick: String?
    /// The files panel's chosen row is the one of this name, and the tree holds the keys, within
    /// `seconds`.
    var filesChosen: String?
    /// The files panel's row of this name double-clicked on its name as a person does.
    var filesDoubleClick: String?
    /// The files panel's line's button of this title clicked.
    var filesButton: String?
    /// The door holds every listing from now on (true) or answers them (false).
    var filesHold: Bool?
    /// The door's watch ticks each second (true) or falls silent (false).
    var filesTicks: Bool?
    /// The door ends every files connection with this record and code (`workspace_stopped`).
    var filesEnd: [String]?
    /// The door drops every files connection with no word.
    var filesDrop: Bool?
    /// A files connection's waits between its attempts from now on: `held` until a later step,
    /// `passed` with no time spent, or `real` again (``FilesWaits``).
    var filesWaits: FilesWaits.Kept?
    /// The window in both looks, then right to left in both, saved as `window/<this>`.
    var filesShot: String?
    /// `[row, action]`: the files panel's row's action run as its menu item runs it.
    var filesAct: [String]?
    /// `[row, item]`: the row clicked, its ⋯ clicked and the item chosen from the menu while AppKit
    /// tracks it; then the name field holds the keys.
    var filesMenuAct: [String]?
    /// This name typed into the open name field, and ⏎.
    var filesName: String?
    /// The open name field says this under it ("" nothing), within `seconds`.
    var filesNameSays: String?
    /// A click as a person makes it in the open name field, which must then hold the keys.
    var filesNameClick: Bool?
    /// `[row, folder]`: the row dropped into the folder's row ("" the root), as a drag drops it.
    var filesDropInto: [String]?
    /// The pointer held over the files panel's row of this name, through changes of look and
    /// direction, until its ⋯ shows within `seconds`; "" gives the pointer back.
    var filesHover: String?
    /// `[row, shot]`: the row's context menu popped up as a right-click shows it, the whole screen
    /// taken in both looks as `window/<shot>`, then the menu closed.
    var filesMenu: [String]?
    /// The files panel's head says this root (Open as Root), within `seconds`.
    var filesRoot: String?
    /// Up One Level in the panel's head clicked; its head then says this root, within `seconds`.
    var filesUp: String?
    /// The panel's inner edge dragged this many points outward by the mouse, the panel as much wider.
    var filesWiden: Double?
    /// The delete question asks this, within `seconds`.
    var filesAsks: String?
    /// The panel's question answered by its button of this title.
    var filesAnswer: String?
    /// `[row, name]`: the files panel's row drawn as the row a drag over it would drop into, shot
    /// in both looks under the name, then drawn as it was.
    var filesTarget: [String]?
    /// `[name, row]`: a file of this name and 600 KiB, made on this Mac, dropped on the row ("" past
    /// the rows), as a drag from Finder drops it.
    var filesDropFile: [String]?
    /// `[name, row]`: a file of this name, made on this Mac, dragged by a real dragging session
    /// from a window of the drive's own and let go over the row ("" past the rows): the drag must
    /// end taken, or, with a third word `refused`, end taken by nothing.
    var filesDrag: [String]?
    /// A drag of a file over the focused terminal, which must show its edge, shot in both looks under
    /// this name; then the drag gone, and the edge with it.
    var terminalTarget: String?
    /// A file of this name and 600 KiB, made on this Mac, dropped on the focused terminal, as a drag
    /// from Finder drops it.
    var terminalDropFile: String?
    /// A file of this name, made on this Mac, dragged by a real dragging session from a window of
    /// the drive's own and let go over the focused terminal: the drag must end taken.
    var terminalDrag: String?
    /// A drag of a file over the chat in front, whose box must wear its edge, shot in both looks
    /// under this name; then the drag gone, and the edge with it.
    var chatTarget: String?
    /// Items of these names, made on this Mac, dropped on the chat in front as a drag from Finder
    /// drops them: `.png` a picture, a name ending in `/` a folder of two files, 372 KiB then
    /// 228 KiB, any other a file of 600 KiB. They must be taken, or, with a last word `refused`,
    /// taken by nothing.
    var chatDropFiles: [String]?
    /// `[name, title]`: a real click on the control of this title ("Remove", "Try Again") of the
    /// chip of this name in the chat in front's box.
    var chatChipClick: [String]?
    /// `[name, place]`: a file of this name, made on this Mac, dragged by a real dragging session
    /// from a window of the drive's own and let go over the chat in front, on its `box` or its
    /// `conversation`: the drag must end taken.
    var chatDrag: [String]?
    /// True: the door stops reading the next drop at its first bytes, and a drop said done stays
    /// said, until false lets both go on.
    var dropHeld: Bool?
    /// With `dropHeld` true: the door stops once it holds this many KiB of the next drop, the
    /// files before that whole and said held, in place of at its first bytes.
    var dropHeldKiB: Int64?
    /// The door refuses the next drop in these words.
    var dropRefused: String?
    /// `[name, KiB]`: the workspace holds a file of this name and size at its root, listed there.
    /// From here downloads land in a scratch folder of this Mac, emptied now, and Show in Finder
    /// is the drive's own: no step writes to the person's Downloads or brings Finder forward.
    var downloadFile: [String]?
    /// True: the door stops before the second read it is asked from now, and a download said done
    /// stays said until `dropHeld` false lets it go; false: the door reads on.
    var downloadHeld: Bool?
    /// `[landed, name]`: the scratch folder holds `landed`, byte for byte the workspace's file
    /// `name`, marked as a downloaded file is, and Show in Finder was last asked to show it.
    var downloadLanded: [String]?
    /// `[shot, row, row…]`: the rows chosen together, the first one's context menu popped up as a
    /// right-click shows it, the whole screen taken in both looks as `window/<shot>`, then closed.
    var filesMenuOfAll: [String]?
    /// The File menu popped up as it is for whoever holds the keys now, the whole screen taken in
    /// both looks as `window/<this>`, then the menu closed.
    var fileMenuShot: String?
    /// A toast of the tab says this, its lines joined by " · " ("": no toast shows), within
    /// `seconds`.
    var toastSays: String?
    /// The tab's toasts say exactly these, oldest first, each its lines joined by " · ", within
    /// `seconds`.
    var toastsSay: [String]?
    /// This many toasts stand as the stack stands them: each as wide as a toast is in this tab,
    /// the newest 16 pt in from the tab's trailing edge and its foot, each older one 8 pt above
    /// the one after it, none past the tab's top.
    var toastsStand: Int?
    /// The workbench laid out right to left, or left to right again.
    var workbenchRightToLeft: Bool?
    /// A real click on the button of this title of the newest toast that shows one.
    var toastClick: String?
    /// The selected tab's content stands where it did at the first step naming this scene, which
    /// only notes where: before, under and after a toast, nothing is framed again.
    var contentKept: String?
    /// The workspace terminal focused was typed exactly this (`<session>` standing for its session's
    /// name), pasted with no line break after it; then it is shown there, as the shell echoes what
    /// it is typed.
    var terminalTyped: String?
    /// The files panel measured against the spec's figures: opening, a 5,000-entry listing,
    /// scrolling it, a change, a burst of 2,000.
    var filesBudgets: Bool?
    /// The tab's terminal floods at the panes4 load while the panel beside it is open and its tree
    /// changes: the flood judged as each panes4 flood is, and each change to the screen.
    var filesFlood: Bool?
    /// File `[name, text]` under the workspace's root now holds `text`: written as an agent would.
    var fileWrite: [String]?
    /// The file `name` under the root opened from the tree into the tab's file pane.
    var fileOpen: String?
    /// File `[name, picture]` under the root now holds a picture made here: `chart` (an opaque PNG
    /// of one-pixel lines), `clear` (a see-through PNG), `photo` (a 4,000 × 3,000 JPEG), `moving`
    /// (a GIF that rests on its second frame), `huge` (a PNG of 132 megapixels of one grey), `cut`
    /// (the chart, its end missing), `""` (the file removed).
    var imageWrite: [String]?
    /// `[start, end]`: the quiet line over the drawn image begins and ends so, within `seconds`.
    /// An `end` of "" is the fitted image, which says no zoom: it is centred in its pane with the
    /// scale's room around it, on whole screen pixels. An `end` of "%" is a zoom other than the
    /// one the last such step saw: which percent a step lands on is the screen's scale's to say.
    var imageSays: [String]?
    /// A click on the middle of the image.
    var imageClick: Bool?
    /// The animated image is on this frame, within `seconds`, with motion let for as long as the
    /// step takes (GitHub's macOS images turn Reduce Motion on, under which it stands on its first).
    var imagePlaying: Int?
    /// The window with the image's scrollers shown, in both looks, then right to left in both.
    var imageShot: String?
    /// The file pane's sentence begins so, within `seconds`.
    var fileSentence: String?
    /// The file pane shows exactly this text, typed in once whole, within `seconds`.
    var fileShows: String?
    /// Typed at the end of the file pane's text.
    var fileType: String?
    /// The file pane's one line says this ("" none), within `seconds`.
    var fileNote: String?
    /// The file pane is unsaved (true) or clean (false).
    var fileUnsaved: Bool?
    /// Compare pressed: the conflict sheet is up with these actions.
    var fileCompare: [String]?
    /// The conflict sheet's button of this title pressed: that sheet goes (another may come).
    var fileSheet: String?
    /// The workspace terminal focused prints this line, as a compiler would.
    var terminalPrints: String?
    /// ⌘-click on this text where the workspace terminal focused shows it: a path it opens.
    var fileCommandClick: String?
    /// The file pane went to this line: the caret on it and the line on its band, within `seconds`.
    var fileAtLine: Int?
    /// The files panel's tree shows a row of this name (of this path under the root when it holds a
    /// "/"), within `seconds`.
    var filesRowShown: String?
    /// The files panel's tree shows no row of this name (of this path under the root when it holds a
    /// "/"), within `seconds`.
    var filesRowGone: String?
    /// The workspace terminal focused says this in its own card, within `seconds`.
    var terminalSays: String?
    /// The conflict sheet up says this as its heading, within `seconds`.
    var fileSheetSays: String?
    /// The workspace's bytes the file pane holds for Compare are this text, within `seconds`.
    var fileTheirs: String?
    /// The workspace's file `[name, text]` holds exactly this text, within `seconds`.
    var fileHolds: [String]?
    /// A 4 MB file opened, ⌘S pressed while the view still takes it: the save refuses in words and
    /// writes nothing, and the file is typed in once whole, still as it was.
    var fileSaveWhileLoading: Bool?
    /// The file pane closed, as its × is pressed: a clean pane closes at once.
    var fileClose: Bool?
    /// ⌘S in the file pane.
    var fileSave: Bool?
    /// The conflict sheet is up, brought by a save, with these actions.
    var fileSheetUp: [String]?
    /// The next save refused as `[code, words]`, nothing written.
    var fileRefuseSave: [String]?
    /// File `name` under the root deleted on the workspace.
    var fileRemove: String?
    /// The look switched to dark and back with the file open: nothing over the terminal, and no
    /// bitmap given to what lies over it, before, during or after.
    var fileLookSwitch: Bool?
    /// The spec's figures for the file pane, each gated at its ceiling.
    var fileBudgets: Bool?
    /// Sign Out pressed on the account, answered no further: what follows it asks.
    var signOutNow: Bool?
    /// The Workspaces card while the app asks who is signed in, as a launch onto the section shows
    /// it, drawn at 2x in both looks as `<name>-<look>.png`; the answer is a later step's.
    var askingWhoIsSignedIn: String?
    /// A ticket was asked with these fields (`{"action": "open", "workspace": "dock"}`), within
    /// `seconds` (15 by default).
    var ticketAsked: [String: String]?
    /// The app is asked to quit, as Quit Sail does, from the run loop: AppKit waits in the quit
    /// until a sheet it asks on is answered, which a later step does.
    var quit: Bool?
    /// The whole screen in both looks, a sheet over the window included, saved as `window/<this>`.
    var shotScreen: String?
    /// The whole screen in both looks with the tooltip of the window's control saying `tooltipOf` up,
    /// saved as `window/<this>`.
    var tooltipShot: String?
    var tooltipOf: String?
    /// The focused pane's session kept for `listed`.
    var remember: Bool?
    /// The session `remember` kept is listed live by the host, or not, within `seconds`.
    var listed: Bool?
    /// The context menu of the selected tab's pane, or of the tab, at `at`, asked as a right-click
    /// asks it (a pane is focused first, a tab selected); it must hold `items` ("-" a separator),
    /// and `choose` is done as a click on it.
    var contextMenu: String?
    var at: Int?
    var items: [String]?
    var choose: String?
    /// The focused pane's cursor blinks: two frames a blink apart differ only in the cursor's cell;
    /// unfocused, nothing is drawn and nothing wakes; blinking, its display link does not fire; the
    /// wakeups a second are reported.
    var blink: Bool?
    /// Another copy of Sail's host and this app (third, fourth and fifth runs): "kept" (it has a
    /// client, so the app asked nothing of it, ended nothing and said what holds it), "free" (the
    /// host serving lists no session with a client: a client that quit has been seen to leave),
    /// "ended" (every live session of that host is ended, so it holds nothing). Of a host from
    /// before the handover: "replaced" (no client and nothing live: the app ended it without a word,
    /// and the host it started serves, the only one), "used" (a live session and no client: the app
    /// ended nothing and said nothing, the host lists the session and replays its bytes). Of one
    /// that hands over: "handed" (no client: asked, it became this build's copy without a word, the
    /// only host, and the app started none), "carried" (so handed over, it still lists its live
    /// session, whose bytes replay).
    var otherHost: String?
    /// The app's window as the screen shows it (`screencapture -l`, so what AppKit draws in the
    /// title bar and the Metal layers are in it), in the light look and the dark, saved as
    /// `window/<this>-light.png` and `-dark.png` beside the runs' folders.
    var shot: String?
    /// The focused pane's context menu open, the whole screen taken while it shows, in both looks.
    var shotMenu: String?
    /// The window in full screen, the whole screen taken, in both looks; then out of full screen.
    var fullScreen: String?
    /// The window into full screen (true) or out of it (false), and left there.
    var inFullScreen: Bool?
    /// Every process of this account whose command line holds this is ended (`pkill -U <uid> -f`);
    /// none running is no failure.
    var kill: String?
    /// The tab strip's hit testing: a tab's middle reaches the tab, the empty end moves the window.
    var stripHits: Bool?
    /// The bar's Files says these words within `seconds` (5 by default), enabled unless
    /// `barFilesOff`, as `barFiles` in WorkbenchSteps checks.
    var barFiles: String?
    var barFilesOff: Bool?
    /// The bar's Files clicked as a person clicks it, its mouse-up queued before its mouse-down is
    /// sent, since the button's own tracking loop waits for the mouse-up.
    var barFilesPress: Bool?
    /// The bar's ⋯ clicked as a person clicks it, left to right and right to left, in both looks,
    /// each menu shot under this name (and it with `-rtl`): the tab's menu opens laid out so, 2 pt
    /// under ⋯'s box from its trailing corner.
    var barMore: String?
    /// The four-pane measure (scenario 32), the look switched with their scrollback full among it.
    /// Its own waits reach 180 + 60 s, so its script gives `seconds` (300) as the step's whole budget,
    /// which ci/drive's hang watcher reads.
    var panes4: Bool?
    /// "menu": `panes4`'s looks switched by clicks on the user menu's Appearance, the menu open
    /// over the panes, not by the system's appearance changing.
    var switchBy: String?
    /// Makes the colour asker, once, at ``Driver/colourAsker``.
    var colourScript: Bool?
    /// The app's look set to "light", "dark" or "system" (the system's again), as the system's
    /// appearance changing sets it; the shell must take it and every terminal shown draw a frame
    /// in its palette within 5 s.
    var look: String?
    /// Waits this many seconds.
    var wait: Double?
    /// Each pane of the selected tab shows a line `winch-<columns>` (a program printing one at each
    /// SIGWINCH) only for each time the last divider drag held still for the session's resize hold,
    /// and once at its end, the last its view's grid, within `seconds`: one size per settle (W5),
    /// whatever pace the machine let the moves keep.
    var onceResized: Bool?
    /// The focused pane's screen must not hold this text.
    var absent: String?
    /// The focused pane's screen holds `occurs` exactly `times` times, within `seconds`.
    var occurs: String?
    var times: Int?
    /// The focused pane's program sets its title this many times: no arrangement may be written.
    var titleBurst: Int?
    /// ⌃⌘→ pressed this many times at once: the arrangement is written once, after.
    var dividerBurst: Int?
    /// Keeps the focused pane's view; `heldPaused` finds its display link paused while its tab is
    /// hidden, and `heldResumed` finds it drawing again once shown.
    var hold: Bool?
    var heldPaused: Bool?
    var heldResumed: Bool?
    /// Keeps the focused pane's top line; `sameTop` finds it there still.
    var markTop: Bool?
    var sameTop: Bool?

    /// The strip's count clicked as a person clicks it, and while AppKit tracks its menu the menu
    /// must list this many tabs as the Window menu does (titles, keys, the selected checked); then
    /// `chooseTab` (from 1) is chosen, and that tab must come to be selected and shown whole.
    var tabsMenu: Int?
    var chooseTab: Int?
    /// The count's menu open, the whole screen taken while it shows, in both looks.
    var tabsMenuShot: String?
    /// The menu bar's Window menu lists this many tabs, each as the count's menu lists it.
    var windowMenuTabs: Int?
    /// The menu bar's Sail menu starts with these items, a separator said as "".
    var appMenu: [String]?

    /// The workbench: panes in each tab, the selected tab and focused pane (from 0, reading order),
    /// the selected tab's pane frames as fractions of its room `[x, y, width, height]`, and points
    /// added to each when four more are given, within 1 pt;
    /// whether a pane is zoomed, each tab's title.
    struct Expected: Decodable {
        var tabs: [Int]?
        var selected: Int?
        var focus: Int?
        var frames: [[Double]]?
        var zoomed: Bool?
        var titles: [String]?
        /// Which of the selected tab's panes lie under the scrim, in reading order.
        var dimmed: [Bool]?
        /// "No terminal is open" shows.
        var empty: Bool?
        /// Which tabs the strip marks as holding a terminal that may still be running.
        var unended: [Bool]?
    }

    /// Harnesses no client knows, by display name, listed after the golden's own: those in `risky`
    /// with a second mode that warns, those in `unavailable` not installed in harbor.
    struct MadeUpAgents: Decodable {
        var offers: [String]
        var risky: [String]?
        var unavailable: [String]?
    }
    /// A chat item logged in the newest chat the drive's chat server holds: its type and the
    /// fields given in place of the server's own.
    var chatAppend: ChatAppend?
    /// `chatAppend` this many times over, each a message: a long conversation.
    var chatMany: Int?
    /// An answer streamed into the newest chat this many pieces over, each timed to the screen,
    /// then a message carrying a file timed to its chip: said and kept as figures.
    var chatStream: Int?
    /// `round`'s steps run this many times over, as a person opens and closes things for an hour:
    /// the app's footprint read before, after each round and at the end, said and kept as figures,
    /// judged by nothing but each step's own result.
    var rounds: Int?
    var round: [Step]?
    /// A turn is open, or not, in the newest chat: a message sent meanwhile is queued.
    var chatTurn: Bool?
    /// The newest chat ended on the server.
    var chatEnd: Bool?
    /// The chat server restarts: every read it holds is dropped.
    var chatRestart: Bool?
    /// The chat server answers every read it holds with no items.
    var chatBoundPasses: Bool?
    /// The chat server ends the sign-in: every call answered as signed out.
    var chatSignOut: Bool?
    /// The chat in front says each of these, within `seconds` (10 by default).
    var chatSays: [String]?
    /// With `chatSays`: the chat in front says none of these.
    var chatSaysNot: [String]?
    /// The message that shows this sentence selected from it to the message's end as a person does
    /// (a click before its first letter, then Shift-End) and shot as `chatSelectShot` in both looks:
    /// selected again in each, as a look change makes the rows, and a selection with them, anew.
    var chatSelect: String?
    var chatSelectShot: String?
    /// The chat in front's conversation scrolled to its top.
    var chatScrollTop: Bool?
    /// The chat in front's Jump to Latest clicked, as the person does to read on after a card.
    var chatJump: Bool?
    /// So many chats were ended on the server (`:end`), within `seconds` (10 by default).
    var chatEnds: Int?
    /// The strip's tabs between them show each of these marks, within `seconds` (10 by default).
    var tabMarks: [String]?
    /// ⌘T pressed until a tab that needs the person is out of sight, its dot on the strip's count,
    /// at most this many times.
    var newTabsUntilACountDot: Int?
    /// New session's Form segment of this word, Chat or Terminal, clicked with real mouse events
    /// through the panel's own window.
    var newSessionForm: String?
    /// The newest chat's queued messages delivered, as the server logs them once its turn ends.
    var chatDeliver: Bool?
    /// The chat in front's signed-out line's Sign In pressed.
    var chatSignIn: Bool?
    /// The sign-in sheet says each of these, its terminal's text among them, within `seconds` (10
    /// by default).
    var signInSays: [String]?
    /// The harness's sign-in the runner runs prints this, each line break a terminal's.
    var signInPrints: String?
    /// The harness's sign-in ends as its host says it ends: `exited(0)`, `exited(1)`.
    var signInEnds: String?
    /// The sign-in sheet's button of this title pressed, Cancel, Open Sign-In Page or Try Again.
    var signInPress: String?
    /// So many sign-in pages were opened in the browser, within `seconds` (10 by default).
    var signInOpened: Int?
    /// The sign-in's terminal was typed exactly this; then it shows it, as the harness echoes it.
    var signInTyped: String?
    /// The pointer put over the control in the window that says this (a button's title or tooltip,
    /// a tab's title, the open user menu's Appearance segment), within `seconds` (5 by default),
    /// held there through changes of look; "" gives it back.
    var pointerOver: String?
    /// The button of this title, or the line opening what it names, on the newest card of the chat
    /// in front that offers one, or the newest tool row of those words that opens, clicked with
    /// real mouse events, within `seconds` (10 by default).
    var chatPress: String?
    /// The last call the chat server took that is not a read had this JSON body, within `seconds`.
    var chatPosted: String?
    /// The chat in front's mode of this label chosen by real clicks: its mode control, then its row.
    var chatMode: String?
    /// The chat in front's mode menu is dimmed (true) or offered (false), within `seconds`.
    var chatModeDimmed: Bool?
    /// The chat in front's modes shot open over its mode control in both looks: opened by a real
    /// click on the control, its second row highlighted by two ↓, then closed by Escape, the keys
    /// back in the composer's field; opened anew in each look, since a change of look closes them.
    var chatModeMenuShot: String?
    /// The chat in front's model of this label chosen by real clicks: its model control, then its
    /// row.
    var chatModel: String?
    /// The chat's harness refuses, in these words, the model the chat in front asked for last: the
    /// last item it read, so a step before this one waits for its control to say that model.
    var chatModelRefused: String?
    /// The chat in front's models shot open over its model control in both looks, opened by a
    /// real click on the control in each, the whole list inside the window, then closed by Escape
    /// with the keys back in the composer's field.
    var chatModelMenuShot: String?
    /// ``chatModelMenuShot`` with the chat in front laid out right to left for each shot, and left
    /// to right again after.
    var chatModelMenuRightToLeftShot: String?
    /// The chat in front's / list shot in both looks with ↓ pressed down to its last row, which is
    /// highlighted and in sight in a list as tall as its first ten rows, the keys still in the composer's
    /// field; one more ↓ goes round to its first row.
    var chatSkillsScrolledShot: String?
    /// The pointer resting on the middle of the chat in front's Jump to Latest over a choice, read
    /// by every control in the conversation as a click there reaches it: the pill lit, the choice
    /// under it dark.
    var chatJumpOverChoice: Bool?
    /// The chat in front's composer holds these words, as if typed over what it held.
    var chatDraft: String?
    /// A real click on the chat in front's empty box, on its words that say what to ask, takes the
    /// keys from whoever held them, and these words typed next are in the box, which is then
    /// emptied again.
    var chatBoxTakes: String?
    /// The chat server lists project harbor's workspaces as these, running and the person's, and
    /// in each the live chats opened there: the sweep's listings are its from now on.
    var sessionsListed: [String]?
    /// The chat server holds each sessions listing from now on, as a control plane that does not
    /// answer (true), or answers those it holds and holds no more (false).
    var sessionsHeld: Bool?
    /// Another client of the person's opens a chat in this workspace of harbor: the newest chat,
    /// which the chat steps log into.
    var chatElsewhere: String?
    /// The chat server refuses the next call of this kind ("end", "send", …) as this golden.
    var chatRefuses: [String]?
    /// The strip's last tab comes to hold the newest chat with this mark ("unseenTurn", …) within
    /// `seconds`, and is then chosen from the Window menu.
    var adoptedLast: String?
    /// The empty card's words hold the first of these and its button is titled the second, if any,
    /// none of them holding any of `chatSaysNot`, within `seconds`.
    var emptySays: [String]?
    /// The empty card's button clicked.
    var emptyPress: Bool?
    /// The chat in front's composer holds the keys within `seconds`, or not.
    var composerHoldsKeys: Bool?
    /// The new chat in front's workspace menu opened by a click on the bar, shot in both looks.
    var barMenuShot: String?
    /// The new chat in front's workspace menu opened by a click, its item titled so chosen.
    var barChoose: String?
    /// The bar's workspace name is cut at its end, its tooltip saying it whole (true); or whole,
    /// with no tooltip (false).
    var barCut: Bool?
    /// The strip's + clicked: New session opens for this workspace, hanging from the + and inside
    /// the window.
    var plusOpens: String?
    /// The banner of the chat in front: its action titled so pressed.
    var chatBannerPress: String?
    /// The newest chat is held by no tab once the sweep under way ended.
    var newestNotAdopted: Bool?
    /// The Sessions card laid out right to left, or left to right again.
    var benchRightToLeft: Bool?
    /// These recorded frames written to the channels' stream, once one is open.
    var streamFrames: [StreamFrame]?
    /// The channels' stream ends, as a dropped network ends it.
    var streamEnds: Bool?
    /// The Channels sidebar's rows say these names, ", unread" after one with something unread.
    var channelsSidebar: [String]?
    /// The chosen channel's threads say these (``ThreadsPane/said``) within `seconds`.
    var threadsSay: [String]?
    /// The chosen channel's header says this of the connection, "" for nothing.
    var channelHeaderSays: String?
    /// The thread row of this title, or the row that reads older threads, clicked.
    var chooseThread: String?
    /// The Channels sidebar's row of this name clicked: the section shows that channel.
    var chooseChannel: String?
    /// The channel of this id holds no thread from now on, as the goldens desk answers it.
    var channelEmpty: String?
    /// The pointer held over the thread row of this title; "" gives it back.
    var hoverThread: String?
    /// This Mac's row of the Channels sidebar clicked: the This Mac workbench shows.
    var chooseThisMac: Bool?
    /// Each of these routes was asked so many times in all, within `seconds`.
    var channelsAsked: [String: Int]?
    /// The Channels section laid out right to left, or left to right again.
    var channelsRightToLeft: Bool?
    /// The Channels section's columns fit it: the threads at least their least width.
    var channelsFit: Bool?
    /// From now on a route is answered by a recorded example of the wire.
    var wireAnswers: WireAnswer?
    /// The open thread says these, line by line (``ThreadPane/said``), within `seconds`.
    var threadSays: [String]?
    /// The newest button of this title in the thread pane clicked, or "steps" its folded work's line.
    var threadClick: String?
    /// The thread pane's composer takes the keys.
    var threadFocus: Bool?
    /// The server ends the sign-in the channels' store asks under: their calls are refused from now on.
    var channelsSessionEnds: Bool?
    /// So many of the channels' commands (a post, a new thread, an answer, a stop, a read mark) were asked since their session ended,
    /// counted once the main actor has run 200 turns, so a command a step set going has reached the desk.
    var channelsWritten: Int?
    /// The thread pane says, or no longer says, in a banner over its rows that its read failed.
    var threadWarns: Bool?
    /// New Channel's name field clicked and this typed into it, in place of what it held.
    var newChannelType: String?
    /// The button of this title on New Channel clicked.
    var newChannelClick: String?
    /// New Channel says each of these facts within `seconds`: "Create on" or "Create off", "Creating", "the name <name>", "the name
    /// off", "says <words>" for what is said under the name, "help <words>"; "closed" once it is not up.
    var newChannelIs: [String]?
    /// The channel's members button clicked and Add People, the last row of the list it opens, clicked: its sheet is up.
    var addPeopleOpen: Bool?
    /// Add People's filter clicked and this typed into it, in place of what it held.
    var addPeopleType: String?
    /// The button of this title on Add People clicked: Add, Cancel, or Try Again in its list's place.
    var addPeopleClick: String?
    /// Add People says each of these facts within `seconds`: "Add on" or "Add off", "Adding", "the filter <words>", "the filter
    /// off", "reading", "lists <names, in order>", "chosen <name>", "states <words>" for what its list's place says in place of
    /// rows, "says <words>" for what is said under the filter, "help <words>"; "closed" once it is not up.
    var addPeopleIs: [String]?
    /// The channel's members button counts so many people.
    var membersSay: String?
    /// The members' list opened by a click, then let go of without one: `hidden`, the section hidden as another rail item hides it, or
    /// `removed`, its header taken out of its place; the list is closed, and the section as it was.
    var membersListLetGo: String?
    /// The open thread's `terminal` or `files` button clicked in its header: the pane beside the conversation opens on it, or
    /// closes where it is open.
    var threadOpens: String?
    /// The tab of the pane beside the conversation clicked: `terminal` or `files`.
    var threadTab: String?
    /// The pane beside the conversation closed by a click on its header's `close`, or `back` where it took the conversation's place.
    var threadSideClose: String?
    /// The pane beside the conversation is this within `seconds`: `closed`, or where it stands and what it holds (`beside
    /// terminal`, `in place files`).
    var threadSideIs: String?
    /// The header of the pane beside the conversation says these words after its tabs within `seconds`, and what they mean on
    /// hover after " / " ("v2 · v3 is current / This thread’s computer was made from v2. …"); "" for none.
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
    /// The thread's terminal shows this, attached once in all.
    var threadTerminalShows: String?
    /// The chosen channel's view chosen on its header's switch: `threads`, `board` or `environment`.
    var channelPart: String?
    /// The Environment page says each of these lines (``EnvironmentView/said``), within `seconds`.
    var environmentSays: [String]?
    /// Change Environment's field named as New Project's are (`url N`, `path N`, `cores`, `memory`, `disk`) clicked and the second
    /// typed into it, in place of what it held.
    var environmentSheetType: [String]?
    /// The button, link or size of this title on Change Environment clicked.
    var environmentSheetClick: String?
    /// Change Environment says each of these facts within `seconds`: its title, "<primary> on" or "<primary> off", the size, `url N
    /// <address>`, `path N <folder>`, `path N refused <words>`, "warning <title>" or "refused <title>" over the foot, "Start Over
    /// offered", "Saving" or "Setting Up"; "closed" once it is not up.
    var environmentSheetIs: [String]?
    /// The button of this title in the Environment clicked where it stands, scrolled into view first: the Template section's
    /// action, its build card's Build Again, the edit session's Save, Discard and Start, or what it offers in its terminal's place.
    var templateClick: String?
    /// The template's sheet now asking (Save Template, Discard, Take Over) says each of these facts within `seconds`: "open", its
    /// title, "<confirm> on" or "<confirm> off", its word in flight, "refused <words>", "help <words>"; "closed" once none is up.
    var templateSheetIs: [String]?
    /// Save Template's note clicked and this typed into it, in place of what it held.
    var templateSheetType: String?
    /// The button of this title on the template's sheet clicked; the sheet may stay.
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
    /// The button of the second title under the card of the first clicked.
    var cardNoteClick: [String]?
    /// The card of this title clicked.
    var chooseCard: String?
    /// The Show More at the foot of the board's column of this name clicked.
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
    /// The sidebar's Inbox says this count of open items within `seconds`; "" for none.
    var inboxRail: String?
    /// The sidebar's Inbox clicked.
    var chooseInbox: Bool?
    /// The inbox says these, row by row (``InboxView/said``), within `seconds`.
    var inboxSays: [String]?
    /// The menu of the inbox's row of the first title opened as a person opens it, by the second (`ellipsis`: a click on its ⋯, the
    /// pointer over the row; `right-click`), and its item of the third chosen once AppKit tracks it.
    var inboxMenu: [String]?
    /// The inbox's row of the first title offers the rest, in order, on it and in its menu, within `seconds`.
    var inboxOffers: [String]?
    /// The inbox's row of this title clicked.
    var chooseInboxItem: String?
    /// Whether the store holds the person's inbox open, within `seconds`.
    var inboxHeld: Bool?
    /// What holds the keys in the Channels section within `seconds`: `threads` (its list), `inbox` (its list), `sidebar`, or
    /// `neither`.
    var channelsKeys: String?
    /// The thread open in the Channels section is the one of this title, read, within `seconds`.
    var threadOpen: String?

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
        var seq: Int?
    }
}
