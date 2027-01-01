import Foundation
import SailAPI
import SailPanels
import SailPhoneAgents
import SailPhoneChannels
import SailPhoneConfigure
import SailPhoneConnectors
import SailPhoneComposition
import SailPhoneComputer
import SailPhoneComputerDemo
import SailPhoneInbox
import SailPhoneKnowledge
import SailTouchEditor
import SailPhoneSession
import SailPhoneSessionDemo
import SailPhoneShell
import SailPhoneTerminals
import SailPhoneTerminalsDemo
import SailTouchChat

/// What the launch arguments ask of the demo app. With none, it is the app on the device's own environment. The demo plays the
/// server's recorded wire (``DemoServer``) so every screen can be seen with no server:
///
///     -fake                       the app, signed in, on the recorded wire
///     -fake-signed-out            the app, signed out: sign-in runs against the recorded wire
///     -fake-health ok|hangs|down|notSail   how the demo server answers its health check (default ok)
///     -launch hangs|down          the person's read at launch never answers (the launch's mark draws on) or fails (the server out of
///                                 reach, Try again and Sign out); with -fake
///     -mark-held FRACTION         the launch's drawing mark holds at that part of its cycle (0 to 1), for a frame of it
///     -address TEXT               the server address typed in the sign-in's field
///     -continue                   presses Continue once the sign-in shows (with -address)
///     -welcome NAME               the sign-in shows in a state as its steps would leave it (with -fake-signed-out): back,
///                                 back-signing, back-refused, back-cancelled, back-ended, back-created, enroll, enroll-creating,
///                                 enroll-confirming, enroll-refused, enroll-cancelled, enroll-already-held, change, connecting (``DemoWelcome``)
///     -place NAME                 opens at home, inbox, terminals, terminal:ID (a terminal's screen, by its row's id or its session's
///                                 name), account, channel:NAME, thread:ID, thread:ID/SUB (a sub-thread over its thread), newthread
///                                 or newthread:CHANNEL, search (Search over Home), working (every thread at work, over Home)
///     -fake-inbox full|empty|failed   what the demo's inbox holds: every kind of item, none, or a server that cannot read it
///     -chat-lines N               the demo holds a thread of N lines (-place thread:00000000-0000-7000-8000-000000000999)
///     -fake-stream                an agent says words in the first thread's open turn, as it streams
///     -desk-quiet, -desk-idle     the first channel's routine desk (thread:00000000-0000-7000-8000-000000000707) at rest after a
///                                 quiet run, its ask answered
///     -desk-folded                that desk at rest folding six quiet checks before its wake and two since
///     -fake-recents               the demo's drawer lists places the person last opened (with -fake)
///     -fake-recents-many          ... more of them than the drawer shows before Show more; -fake-recents-few, two
///     -home-scrolled              Home starts at the end of its list, for a frame of the last row over the tab bar
///     -home-folded                Home starts with every section folded (kept for that launch alone)
///     -home-channels-many         the demo company has fifteen channels, for Home's Show all
///     -home busy|quiet|loading|failed|long   Home's reads across channels as ``HomeScript`` plays them: the demo's own, nothing
///                                 needing the person or at work, never answered, refused by the server, or 120 at work with long titles
///     -drawer                     opens with the drawer out (a compact width)
///     -press ID                   the row whose press is named ID (`home-channel-NAME`, others as their press names them) is
///                                 drawn held down, for a frame of a pressed row
///     -inbox-tab open|snoozed|done   the Inbox's list chosen
///     -inbox-open                 the Inbox's first row's thread opened, once the rows arrive
///     -inbox-press                the Inbox's first row that settles what it asks has its primary pressed, once the rows arrive
///     -inbox-edit                 the Inbox's first post to approve has its words open to edit first, once the rows arrive
///     -members-many               every channel holds 128 members, for a pile whose count passes two digits
///     -members-hang               the demo server never answers a channel's members, for People and agents while they are read
///     -inbox-refuses              the demo server refuses every answer to an ask and every resume, in the recorded refusal's words
///     -inbox-answer               the Inbox's first row that answers an agent's ask itself has its first answer pressed
///     -inbox-hangs                the demo server never answers what settles an item from its row, for a frame of a busy button
///     -newchannel                 Home opens with New channel up
///     -newchannel-name TEXT       ... with TEXT typed in its name
///     -newchannel-create          ... and Create channel pressed as it shows
///     -newchannel-hangs           the demo server never answers a new channel; -newchannel-refuses refuses it in the recorded
///                                 words of a name another channel holds (`refusal-channel-create-taken`); -newchannel-invalid in
///                                 those of a name the server's rule refuses (`refusal-channel-create-invalid`)
///     -reads-hang channel|thread  the demo server never answers the first read of a channel's threads, or of a thread, for a
///                                 frame of the page's skeleton
///     -members                    a channel's page or a thread opens with People and agents up
///     -members-large              ... at its large height
///     -channel-earlier            a channel's page opens with its Earlier threads shown
///     -activity medium|large      a thread opens with "In this thread" up, at that height
///     -draft TEXT                 a thread opens with TEXT in its composer, focused, for a frame of the `@` list
///     -newthread-choose channel|agent   a new thread opens with that chip's sheet up
///     -newthread-send TEXT        a new thread sends TEXT as soon as its channel's members are read
///     -newthread-refuses          the demo server refuses every new thread, in the recorded refusal's words
///     -sign-in-refused            the demo server refuses every sign-in to a harness, in the recorded refusal's words
///     -rename                     a thread opens with the rename of its title up
///     -rename-untitled            ... and the demo holds the thread "Launch checklist" (thread:00000000-0000-7000-8000-000000000704)
///                                 untitled
///     -rename-refused             ... and new words in its field are saved as it shows, which the demo server refuses in the
///                                 recorded refusal's words
///     -guided paste|paste-pasted|paste-malformed|failed|device|device-waiting|starting
///                                 a sign-in's sheet up over the app, as the server drives it (WIRE.md 4zk): Claude Code's code to
///                                 paste; ... its page opened and the demo's code in its field; ... a code cut short sent, which the
///                                 demo server refuses in the recorded words; ... a code sent that the harness refused, the sign-in
///                                 over; Codex's code to enter on its page; ... its page opened, waiting; its page on its way.
///                                 With -fake only: off the recorded wire it asks nothing, so no code is ever typed or sent
///     -place artifacts:THREAD     a thread's artifacts over it; artifact:THREAD/ID one artifact's page over that thread (the demo's
///                                 artifacts are of thread:00000000-0000-7000-8000-000000000720, ``DemoArtifacts``)
///     -artifacts none|failed|many   the demo thread's artifacts: none, a server that cannot list them, or 110 read in pages
///     -artifact-bytes hang|gone   an artifact's bytes stop arriving part of the way, or are refused as gone
///     -artifact-share             an artifact the app refuses to open opens with the confirmation to share it up
///     -fake-agents busy|idle|paused|member|empty|failed|loading|many|pause-fails
///                                 the demo's company agents (``DemoAgents``): one of each state; all at rest; every agent held; seen
///                                 by a member who owns none; none; the list refused; never answered; 300 of them (default busy)
///     -place agents, -place agent:NAME   the Agents page, or one agent's page over it: release, chief, deal, eng, court, scout,
///                                 sweeper, pricing, outreach or close (``DemoAgents/Known``)
///     -agent-run-now              an agent's page opens with Run now's question up
///     -agents-pause-all           the Agents page holds every agent as it shows (with -fake-agents pause-fails, refused)
///     -place agent-edit:new, -place agent-edit:deal   a new agent's edit page over the Agents page, or Deal Desk's over its page
///     -fake-agent-writes ok|slow|name-taken|bad-cron|conflict   how the demo answers an agent's edit page (``DemoAgentWrites``)
///     -agent-form-fill            a new agent's page filled as the drawing has it; -agent-form-save presses its check
///     -agent-form-trigger KIND    the trigger sheet up on a new one: schedule, event, webhook, manual, or cron (with -agent-form-cron)
///     -agent-form-cron TEXT       the custom cron typed on the sheet, or the filled page's schedule
///     -agent-form-pick NAME       a pick up: home, reads, posts, asks
///     -agent-form-advanced, -agent-form-delete, -agent-form-conflict   Advanced open; Delete agent asked; another person's change read
///     -agent-form-open-trigger ID a trigger's sheet up on one that exists (Deal Desk's: trg_demo_schedule, trg_demo_event, trg_demo_webhook)
///     -agent-form-add-trigger     a trigger added and not saved yet; -agent-form-no-address   the server's address not known
///     -agent-form-field NAME      a field's sheet up (dailyBudget, budget, name, prompt, model, precheck); -agent-form-typed TEXT in it
///     -search TEXT                Search opens with TEXT typed and asked (with -place search, or -search-open)
///     -search-next TEXT           ... then, once TEXT is found, these words typed: a frame of a search read over what the last found
///     -search-scope SCOPE         Search opens on threads, messages, people, artifacts or knowledge (on the tab, that tile chosen)
///     -search-recents             Search lists searches the person made before
///     -search-open                a channel's page (-place channel:NAME) opens its search, narrowed to it
///     -search-focus               the Search tab opens with its field focused and the keyboard up
///     -fake-search found|none|failed|refused|long|hangs|later   how the demo server searches (``DemoSearch``): its small index,
///                                 nothing found, unable to, refusing the query, long and hostile words, never answering, or
///                                 answering the first search and never a later one
///     -refs-files found|stopped|starting|none   the demo sandbox's thread's `@` list (thread:00000000-0000-7000-8000-000000000725)
///                                 finds the demo's files (``DemoFilesDoor``) as its sandbox runs; offers Start as it is stopped,
///                                 busy as it starts; or no files, as a person who is not its owner sees it. It sets the demo
///                                 sandbox's state as -sandbox does: of the two, the later flag wins
///     -place configure            Configure, from the drawer; configure:compute, configure:skills, configure:connectors its
///                                 pages over it, configure:skill:ID a skill's page over Skills (the demo's skills are
///                                 skill_demo_1 to skill_demo_5, ``DemoFoundations``); environment the first channel's Environment
///                                 over its page
///     -fake-foundations full|empty|failed|loading   the demo's machines, skills and connectors: a company's worth, none, refused,
///                                 never answered (default full)
///     -place configure:templates   Templates over Configure; configure:template:SLUG a template's page over it (backend, data, web,
///                                 ml, ios, legacy, ``DemoTemplates``); configure:template-new the new template's form;
///                                 configure:template-change:SLUG its change
///     -fake-templates full|empty|failed|loading|member   the company's templates: one of each state, none, refused, never answered,
///                                 or one of each to a person who may change none
///     -templates-write ok|hangs|refused|stale   how a write of a template answers; stale, the first change of one finds it changed
///     -template-fill, -template-submit   the form shown is filled, and sent; -template-repos N with N repositories;
///                                 -template-custom with Custom's size; -template-leave Back once filled;
///                                 -template-delete SLUG the list deletes it as it shows;
///                                 -template-press build|build-leave|edit|continue|save|discard|delete|takeover   its page
///                                 presses that as it shows;
///                                 -template-scrolled the page or form starts at its end
///     -fake-personal-skills none  the person has no skills of their own (Skills draws no Yours)
///     -fake-environment current|building|editing|failed|not-set-up|refused|loading   where every channel's Environment stands
///     -place setup                the first channel's Channel setup over its page
///     -fake-setup full|template|no-template|empty|loading|failed|gone   what every channel is set up with: template, agents, skills
///                                 and connectors; its template alone; all but a template; nothing, to one who may only read; never
///                                 answered; refused; gone (``DemoChannelSetup``)
///     -setup-write ok|hangs|refused   how a template's assignment and a skill's attach and detach answer on it
///     -setup-pick template|skill  the page opens with that pick up; -setup-assign SLUG it assigns that template as it opens;
///                                 -setup-scrolled it starts at its end
///     -fake-spend capped|open     the person's server spent $41.80 today, of a $120.00 cap or with none; with neither (or any
///                                 other word), the day's spend as the server recorded it
///     -configure-find TEXT        Skills opens with TEXT in its find field
///     -place configure:connector:ID   a connector's page over Connectors (con_demo_1 Google Workspace whose sign-in ended,
///                                 con_demo_2 Stripe, con_demo_5 Linear MCP, con_demo_mine_1 the person's GitHub, ``DemoConnectors``);
///                                 configure:edit-connector:ID its form over it; configure:catalog the catalog over Connectors;
///                                 configure:add:PLUGIN a new connector of a plugin over the catalog (google-workspace,
///                                 microsoft-365 whose OAuth app is not set up, github, custom-mcp, custom-http-api);
///                                 configure:oauth-app:PROVIDER an OAuth app's page; configure:runner:ID a machine's page over Compute
///                                 (local, run_demo_1, run_demo_4 the person's Mac); configure:enroll Enroll over Compute
///     -connector-pick TOOL        a connector's page opens its tool's pick (gmail.draft)
///     -connector-test             a connector's page tests it as it shows
///     -connector-delete           a connector's page asks to delete it as it shows
///     -connector-sign-in          a connector's page, or a new OAuth connector's, starts its sign-in as it shows
///     -connector-typed TEXT       a new connector's form opens with TEXT as its name (and an address or a host where it needs one)
///     -enroll NAME                Enroll enrolls a Mac named NAME as it shows, for the token's sheet; -enroll-cloud a cloud server
///     -runner-revoke              a machine's page asks to revoke it as it shows
///     -fake-connectors-refuse not-configured|state-expired|provider-refused|not-admin   what the demo server refuses of a sign-in
///                                 or an enrolment
///     -fake-connector-test ok|failed   how a test of a connector answers (default ok)
///     -fake-oauth-apps none       the server holds no OAuth app
///     -fake-sign-in-end code|access_denied|cancel   how the demo's sign-in page ends: sends a code back (default), the provider
///                                 refuses, or the person puts it away
///     -configure-pause-all        Configure holds every agent as it shows (with -fake-agents pause-fails, refused)
///     -place configure:new-skill[:personal]   a new company (or personal) skill's page over Skills; configure:skill-text:ID the
///                                 skill's text over its page; configure:skill-history:ID its history over its page;
///                                 configure:skill-version:ID:N version N over its history
///     -skill-save ok|hangs|slug-taken|too-large|not-admin   how a skill's save answers (``DemoSkills``)
///     -skill-theirs               Ada changes the release notes (skill_demo_2) once its page is open; -skill-deleted someone
///                                 deletes it; -skill-already every channel holds every skill already; -skill-delete-fails a delete
///                                 is refused
///     -skill-name TEXT, -skill-description TEXT, -skill-text TEXT   typed into a skill's page as it opens
///     -skill-saves, -skill-attach, -skill-delete, -skill-edit-text, -skill-names, -skill-roll-back   a skill's page presses its
///                                 check, opens Attach to a channel, asks Delete, opens its text, opens its name's sheet; a
///                                 version's page asks Roll back; -skill-replaces presses the check once Ada's change is told;
///                                 -skill-attach-to CHANNEL attaches it as it opens; -skill-deletes deletes it as it opens;
///                                 -skill-describes opens the line's sheet
///     -fake-whoami unread         the server cannot say what the person may do: nothing is offered, and each page says why
///     -terminals-new              the picker for a new terminal is up
///     -terminals-asks start|keep|stop-keeping   what is asked, as the list shows, of the first sandbox it is offered of
///     -terminals-write ok|hangs|refused|starting|fails   how the demo server answers a start, a keep and a new workspace (``TerminalsScript/Write``)
///     -place workspace            New workspace over Terminals; -workspace-title TEXT, -workspace-template SLUG (data) and
///                                 -workspace-host ID (run_demo_1) fill it; -workspace-pick channel|template|host opens a pick;
///                                 -workspace-creates presses Create, -workspace-leaves Back
///     -terminals-keyboard         a terminal's screen opens with the keyboard up
///     -terminals-reconnecting     every terminal's connection is lost and being made again
///     -place sandbox:THREAD       a thread's sandbox over it; files:THREAD its files over that; folder:THREAD/PATH a folder of them
///                                 (PATH under the sandbox's folder) over Files; file:THREAD/PATH a file's reader over its folder (the
///                                 demo's sandbox is thread:00000000-0000-7000-8000-000000000725, ``DemoComputer``)
///     -sandbox running|stopped|starting|failed|none|behind|other|clean   the demo sandbox's state (``DemoComputer/Mode``);
///                                 the later of it and -refs-files wins
///     -sandbox-delete             the sandbox's page opens with Delete sandbox's sheet up
///     -files ok|slow|lost         how the demo's files answer: at once, never, or losing the connection once it opened
///     -files-find TEXT            Files opens with TEXT in Find
///     -sandbox remote|ended       (with -sandbox) the sandbox runs on a Mac runner, studio-mini; ended, a stop of it does nothing
///     -sandbox-stop               the sandbox's page presses Stop as it opens (with -sandbox ended, the page says why it did nothing)
///     -place kept:THREAD          a thread's kept points over its sandbox; diff:THREAD/PATH what changed in a file (PATH under the
///                                 sandbox's folder) over Files: docs/northwind/pricing.md modified, docs/northwind/renewal-note.md
///                                 added, docs/handbook.md deleted, export.bin binary, app/src/billing/quote.ts too large, README.md
///                                 unchanged (``DemoDiffs``)
///     -kept loaded|empty|loading|refused|live   the demo sandbox's kept points (``DemoComputer/Kept``): refused as a Mac's own
///                                 sandbox is; live, one more told by the stream a moment after the first read
///     -kept-changes few|many|none|truncated|reading|failed   what changed since a point (``DemoComputer/Changes``)
///     -place kept-changes:THREAD/POINT   the files changed since kept point POINT (cp_demo_1, the newest of the person's) over Kept
///     -kept-restore done|working|hangs     how a restore answers: done, refused as an agent works, never
///     -kept-sheet keep|point|deleting|restoring   Kept opens with Keep's sheet up, or the newest point's, its delete asked or its
///                                 restore pressed
///     -place settings             Settings over the app; -place account, Account pushed in it
///     -settings asking|signing-out|refused   Settings opens with Sign out's question up, under way, or pressed on a device that
///                                 will not forget the session, which refuses it in the vault's words
///     -notices on|off|not-asked|unavailable   whether the person let Sail notify them, has not been asked, or the build takes
///                                 no pushes (default off)
///     -passkeys loading|failed    the demo server never answers the person's passkeys, or cannot be reached for them
///     -session ending             the session signed in ends in two days, which the Account page says ends soon
///     -fake-board full|one|needs|empty|loading|failed|raced   the first channel's board (``DemoBoard``): a board of every stage, the
///                                 ready tasks alone, three waiting on the person, none, never answered, the server out of reach, or
///                                 every claim refused as Ada's came first (with no flag the demo's threads are off the board)
///     -board                      a channel's page (-place channel:NAME) opens on its board
///     -channel-menu               a channel's page opens with its menu card up
///     -task-sheet                 a thread (-place thread:ID) opens with its task's sheet up: the demo's board tasks are on
///                                 thread:00000000-0000-7000-8000-000000000704 (ready, waiting), …715 (the person's), …701 (Ada's,
///                                 the person accountable), …702 (in review)
///     -task-press                 ... and its first button pressed as it shows (with -fake-board raced on …703, a ready task of the
///                                 person's, the claim is refused)
///     -place knowledge            the company's Knowledge (as the drawer opens it); knowledge:mine, knowledge:channel the person's own or
///                                 the first channel's; knowledge-folder:PREFIX a folder of the company's over it (policies/); and
///                                 over it knowledge-file:ID a file (``DemoKnowledge/Known``: knw_demo_pricing, knw_demo_accounts,
///                                 knw_demo_agents, knw_demo_launch), knowledge-edit:ID its editor over the file, knowledge-diff:ID
///                                 a change of it over the editor, knowledge-new:PATH a new file's editor, knowledge-history:ID its
///                                 history over the file, knowledge-version:ID its third version against its second over the history
///                                 (knowledge-version-capped:ID as though the history were at the server's 50)
///                                 knowledge-version-first:ID its first version, against nothing, over the history
///     -knowledge full|empty|loading|failed   the demo's knowledge lists (``DemoKnowledge``)
///     -knowledge-save ok|hangs|conflict|refused|moved   how a save (and a restore, a rename) answers
///     -knowledge-history many|one|loading|failed   how a file's history answers
///     -knowledge-restore          a version's page opens with its restore asked; -knowledge-restores sends it as it shows
///     -knowledge-sees-change      a version's notice of someone else's change opens See their change as it shows
///     -knowledge-add-row          a table's page opens with its Add row sheet up; -knowledge-row A|B|C types those values in its
///                                 fields; -knowledge-row-adds presses Add
///     -knowledge-read exact|windowed|large   how an exact read answers: as recorded, without raw, or every file past the editing ceiling
///     -knowledge-rename NAME      a file's page opens with its rename asked and NAME typed; -knowledge-renames presses Rename
///     -knowledge-menu             the Knowledge page opens with its title's card up
///     -knowledge-search TEXT      the Knowledge page opens searching TEXT
///     -knowledge-new TEXT         the Knowledge page opens with New file's name asked and TEXT typed; -knowledge-create presses Create
///     -knowledge-typed TEXT       the editor opens with TEXT in place of the file's words; -knowledge-saves presses Save as it shows
///     -knowledge-delete           a file's page opens with its delete asked
///     -knowledge-replace          the editor, told of someone else's write, presses its check again (Replace is asked)
///     -knowledge-table-end        a table opens scrolled to its last column
///     -knowledge-more-fails       every window of a file past its first is refused; -knowledge-reads-more asks a file's next window
///                                 as it shows, standing at its foot
///     -knowledge-mode rich|text   a Markdown file's editor opens as rich text or as Markdown text
///     -knowledge-select TEXT      the editor selects the first TEXT once it opens
///     -knowledge-styles           the editor opens with its text styles' menu up; -knowledge-link with its link sheet asked;
///                                 -knowledge-edit-menu with its More menu up
///
/// The Terminals' list is in the state ``TerminalsScript`` reads (`-terminals-empty` and the rest).
public struct DemoLaunch: Equatable, Sendable {
    public var fake = false
    public var signedOut = false
    public var health = DemoServer.Health.ok
    public var launch = DemoServer.Launch.reads
    public var inbox = DemoInbox.Mode.full
    /// `-chat-lines N`: the demo holds a long thread of N lines in the first channel (`thread:` names it).
    public var chatLines = 0
    /// `-fake-stream`: an agent says words in the first thread's open turn, as the server streams them.
    public var streamsWords = false
    /// `-desk-quiet` or `-desk-idle`: the first channel's routine desk is at rest after a quiet run, its ask answered.
    public var deskAtRest = false
    /// `-desk-folded`: that desk at rest folds six quiet checks before its wake, and two since.
    public var quietFolds = false
    /// `-inbox-refuses`: the demo server refuses every answer to an ask and every resume.
    public var refuses = false
    /// `-inbox-hangs`: the demo server never answers what settles an item from its row.
    public var hangsInbox = false
    /// `-newchannel-hangs`, `-newchannel-refuses`: how the demo server answers a new channel, where not as recorded.
    public var newChannel: NewChannelScript.Mode?
    /// `-reads-hang`: the first read the demo server never answers.
    public var hangsReads: HangingReads.Mode?
    /// `-members-many`: every channel holds 128 members.
    public var manyMembers = false
    /// `-members-hang`: the demo server never answers a channel's members.
    public var hangsMembers = false
    /// `-newthread-refuses`: the demo server refuses every new thread.
    public var refusesThreads = false
    /// `-sign-in-refused`: the demo server refuses every sign-in to a harness.
    public var refusesSignIns = false
    /// `-rename-refused`: the demo server refuses every rename of a thread.
    public var refusesRenames = false
    /// `-rename-untitled`: the titles the demo holds threads by from the first, by thread (`""` untitled).
    public var titles: [String: String] = [:]
    /// `-guided`: how the demo server answers a sign-in it drives.
    public var guided: GuidedSignInScript?
    /// `-home`: how the demo plays Home's reads across channels.
    public var home = HomeScript.Mode.busy
    /// `-home-channels-many`: the demo company, of its few channels or of many.
    public var company = DemoCompany()
    /// `-fake-agents`: the demo's company agents.
    public var agents = DemoAgents.Mode.busy
    /// `-fake-agent-writes`: how the demo answers an agent's edit page.
    public var agentWrites = DemoAgentWrites.Mode.ok
    /// The state of the demo's Terminals list.
    public var terminals = TerminalsScript.Mode.every
    /// `-terminals-write`: how what is asked of a sandbox, and a new workspace, answers.
    public var terminalsWrite = TerminalsScript.Write.ok
    /// What the person may do cannot be read.
    public var standingUnread = false
    /// `-artifacts`, `-artifact-bytes`: the demo's artifacts and how their bytes arrive.
    public var artifacts = DemoArtifacts.Mode.kinds
    public var artifactBytes = DemoArtifacts.Bytes.arrive
    /// `-fake-search`: how the demo server searches.
    public var search = DemoSearch.Mode.found
    /// `-fake-foundations`, `-fake-environment`, `-fake-spend`: the demo's machines, skills and connectors, its Environments and
    /// the day's spend.
    public var foundations = DemoFoundations.Mode.full
    public var environments = DemoFoundations.Environment.current
    public var spend = DemoFoundations.Spend.recorded
    /// `-fake-setup`, `-setup-write`: what a channel is set up with, and how its writes answer.
    public var setup = DemoChannelSetup.Mode.full
    public var setupWrite = DemoChannelSetup.Write.ok
    /// `-fake-templates`, `-templates-write`: the company's templates, and how their writes answer.
    public var templates = DemoTemplates.Mode.full
    public var templatesWrite = DemoTemplates.Write.ok
    /// `-fake-personal-skills none`: the person has no skills of their own.
    public var personalSkills = true
    /// `-skill-save`, `-skill-theirs`: how a skill's save answers, and whether Ada changes one while its page is open.
    public var skillSave = DemoSkills.Save.ok
    public var skillTheirs = false
    /// `-skill-deleted`, `-skill-already`, `-skill-delete-fails`: someone deletes the release notes while its page is open; every channel
    /// holds every skill already; a delete is refused.
    public var skillDeleted = false
    public var skillAlready = false
    public var skillDeleteFails = false
    /// `-fake-connectors-refuse`, `-fake-connector-test`, `-fake-oauth-apps`, `-fake-sign-in-end`: what the demo server refuses of
    /// connectors and machines, how a test answers, whether it holds an OAuth app, and how the demo's sign-in page ends.
    public var connectorsRefuse: DemoConnectors.Refusal?
    public var connectorTest = DemoConnectors.Test.ok
    public var oauthApps = true
    public var signInEnd = DemoSignInPresenter.End.code
    /// `-sandbox`, `-files`: the demo thread's sandbox and how its files answer.
    public var sandbox = DemoComputer.Mode.running
    public var files = DemoFilesDoor.Mode.ok
    /// Whether every terminal's connection is lost and being made again.
    public var terminalsLost = false
    /// `-kept`, `-kept-restore`, `-kept-changes`: the demo sandbox's kept points, how a restore of one answers, and what changed since
    /// one.
    public var kept = DemoComputer.Kept.loaded
    public var restore = DemoComputer.Restore.done
    public var changes = DemoComputer.Changes.few
    /// Whether the person let Sail notify them, nil where the build takes no pushes (`-notices on|off|not-asked|unavailable`), how long the session signed in lasts (`-session ending`), whether
    /// the device refuses to forget it (`-settings refused`), and how the demo server answers the person's passkeys (`-passkeys`).
    public var notices: NoticePermission? = .denied
    public var sessionLasts: TimeInterval = 30 * 86_400
    public var refusesSignOut = false
    public var passkeys: DemoPasskeysRead.Mode?
    /// `-fake-board`: the demo's board, none where it is not asked for.
    public var board: DemoBoard.Mode?
    /// `-knowledge`, `-knowledge-save`: the demo's knowledge and how a save answers.
    public var knowledge = DemoKnowledge.Mode.full
    public var knowledgeSave = DemoKnowledge.Save.ok
    public var knowledgeHistory = DemoKnowledge.History.many
    public var knowledgeReading = DemoKnowledge.Reading.exact
    public var knowledgeMoreFails = false
    /// What the app is asked to open with.
    public var app = AppLaunch()
    /// `-press ID`: the row whose press is named `ID` is drawn held down, for a frame of a pressed row.
    public var pressHeld: String?

    public init(arguments: [String] = CommandLine.arguments) {
        terminals = TerminalsScript(arguments: arguments).mode
        var recents = false
        var recentPlaces = DemoRecents.places
        var arguments = arguments.makeIterator()
        while let argument = arguments.next() {
            switch argument {
            case "-fake": fake = true
            case "-fake-signed-out": fake = true; signedOut = true
            case "-fake-health": health = arguments.next().flatMap(DemoServer.Health.init(rawValue:)) ?? .ok
            case "-launch": launch = arguments.next().flatMap(DemoServer.Launch.init(rawValue:)) ?? .reads
            case "-mark-held": app.phone.markHeld = arguments.next().flatMap(Double.init)
            case "-address": app.phone.address = arguments.next()
            case "-continue": app.phone.pressContinue = true
            case "-welcome": app.phone.welcome = arguments.next().flatMap { DemoWelcome.state($0, on: .iPhone(.faceID)) }
            case "-drawer": app.phone.drawer = true
            case "-fake-recents": recents = true
            case "-fake-recents-many": recents = true; recentPlaces = DemoRecents.many
            case "-fake-recents-few": recents = true; recentPlaces = DemoRecents.few
            case "-home-scrolled": app.channels.homeScrolled = true
            case "-home-folded": app.channels.homeFolded = true
            case "-home-channels-many": company = .many
            case "-home": home = arguments.next().flatMap(HomeScript.Mode.init(rawValue:)) ?? .busy
            case "-fake-inbox": inbox = arguments.next().flatMap(DemoInbox.Mode.init(rawValue:)) ?? .full
            case "-chat-lines": chatLines = arguments.next().flatMap(Int.init) ?? 0
            case "-fake-stream": streamsWords = true
            case "-desk-quiet", "-desk-idle": deskAtRest = true
            case "-desk-folded":
                deskAtRest = true
                quietFolds = true
            case "-place": place(arguments.next())
            case "-inbox-tab": app.inbox.tab = arguments.next().flatMap(InboxTab.init(rawValue:)) ?? .open
            case "-inbox-open": app.inbox.opensFirst = true
            case "-inbox-press": app.inbox.pressesFirst = true
            case "-inbox-edit": app.inbox.editsFirst = true
            case "-inbox-refuses": refuses = true
            case "-inbox-answer": app.inbox.answersFirst = true
            case "-inbox-hangs": hangsInbox = true
            case "-newchannel": app.channels.newChannel = app.channels.newChannel ?? NewChannelLaunch()
            case "-newchannel-name": app.channels.newChannel = NewChannelLaunch(typed: arguments.next() ?? "", creates: app.channels.newChannel?.creates == true)
            case "-newchannel-create": app.channels.newChannel = NewChannelLaunch(typed: app.channels.newChannel?.typed ?? "", creates: true)
            case "-newchannel-hangs": newChannel = .hangs
            case "-newchannel-refuses": newChannel = .refuses
            case "-newchannel-invalid": newChannel = .invalid
            case "-reads-hang": hangsReads = arguments.next().flatMap(HangingReads.Mode.init(rawValue:))
            case "-members-many": manyMembers = true
            case "-members-hang": hangsMembers = true
            case "-members": app.channels.members = true
            case "-members-large": (app.channels.members, app.channels.membersLarge) = (true, true)
            case "-members-add": (app.channels.members, app.channels.membersLarge, app.channels.membersAdding) = (true, true, true)
            case "-channel-earlier": app.channels.earlierOpen = true
            case "-activity": app.channels.activity = arguments.next() == "large" ? .large : .medium
            case "-draft": app.channels.draft = arguments.next()
            case "-newthread-choose": app.channels.newThreadChoosing = arguments.next()
            case "-newthread-send": app.channels.newThreadSends = arguments.next()
            case "-newthread-refuses": refusesThreads = true
            case "-sign-in-refused": refusesSignIns = true
            case "-rename": app.channels.rename = .open
            case "-rename-untitled":
                app.channels.rename = .open
                titles[DemoThreads.Known.launchChecklist] = ""
            case "-rename-refused":
                app.channels.rename = .save(Self.refusedTitle)
                refusesRenames = true
            case "-guided": guide(arguments.next())
            case "-artifacts": artifacts = arguments.next().flatMap(DemoArtifacts.Mode.init(rawValue:)) ?? .kinds
            case "-artifact-share": app.channels.artifactShare = true
            case "-artifact-bytes": artifactBytes = arguments.next().flatMap(DemoArtifacts.Bytes.init(rawValue:)) ?? .arrive
            case "-fake-agents": agents = arguments.next().flatMap(DemoAgents.Mode.init(rawValue:)) ?? .busy
            case "-agent-run-now": app.agents.asksRunNow = true
            case "-agents-pause-all": app.agents.pausesAll = true
            case "-fake-agent-writes": agentWrites = arguments.next().flatMap(DemoAgentWrites.Mode.init(rawValue:)) ?? .ok
            case "-agent-form-fill": app.agents.form.fills = true
            case "-agent-form-save": app.agents.form.saves = true
            case "-agent-form-trigger": app.agents.form.trigger = arguments.next()
            case "-agent-form-cron": app.agents.form.cron = arguments.next()
            case "-agent-form-pick": app.agents.form.pick = arguments.next()
            case "-agent-form-advanced": app.agents.form.advanced = true
            case "-agent-form-delete": app.agents.form.asksDelete = true
            case "-agent-form-conflict": app.agents.form.conflicts = true
            case "-agent-form-open-trigger": app.agents.form.opensTrigger = arguments.next()
            case "-agent-form-add-trigger": app.agents.form.addsTrigger = true
            case "-agent-form-no-address": app.agents.form.hidesAddress = true
            case "-agent-form-field": app.agents.form.field = arguments.next()
            case "-agent-form-typed": app.agents.form.typed = arguments.next()
            case "-search": app.channels.search = arguments.next()
            case "-refs-files": sandbox = Self.referenceFiles[arguments.next() ?? ""] ?? .running
            case "-search-next": app.channels.searchNext = arguments.next()
            case "-search-scope": app.channels.searchScope = arguments.next()
            case "-search-recents": app.channels.searchRecents = Self.searches
            case "-search-open": app.channels.searchOpens = true
            case "-search-focus": app.channels.searchFocused = true
            case "-fake-search": search = arguments.next().flatMap(DemoSearch.Mode.init(rawValue:)) ?? .found
            case "-fake-foundations": foundations = arguments.next().flatMap(DemoFoundations.Mode.init(rawValue:)) ?? .full
            case "-fake-environment": environments = arguments.next().flatMap(DemoFoundations.Environment.init(rawValue:)) ?? .current
            case "-fake-spend": spend = arguments.next().flatMap(DemoFoundations.Spend.init(rawValue:)) ?? .recorded
            case "-fake-personal-skills": personalSkills = arguments.next() != "none"
            case "-fake-setup": setup = arguments.next().flatMap(DemoChannelSetup.Mode.init(rawValue:)) ?? .full
            case "-setup-write": setupWrite = arguments.next().flatMap(DemoChannelSetup.Write.init(rawValue:)) ?? .ok
            case "-fake-templates": templates = arguments.next().flatMap(DemoTemplates.Mode.init(rawValue:)) ?? .full
            case "-templates-write": templatesWrite = arguments.next().flatMap(DemoTemplates.Write.init(rawValue:)) ?? .ok
            case "-template-fill": app.configure.templates.fills = true
            case "-template-submit": app.configure.templates.submits = true
            case "-template-repos": app.configure.templates.repositories = arguments.next().flatMap(Int.init) ?? 1
            case "-template-custom": app.configure.templates.custom = true
            case "-template-leave": app.configure.templates.leaves = true
            case "-template-delete": app.configure.templates.deletes = arguments.next()
            case "-template-press": app.configure.templates.presses = arguments.next()
            case "-template-scrolled": app.configure.templates.scrolled = true
            case "-setup-pick": app.configure.setup.picks = arguments.next()
            case "-setup-assign": app.configure.setup.assigns = arguments.next()
            case "-setup-scrolled": app.configure.setup.scrolled = true
            case "-configure-find": app.configure.finding = arguments.next()
            case "-configure-pause-all": app.configure.pausesAll = true
            case "-skill-save": skillSave = arguments.next().flatMap(DemoSkills.Save.init(rawValue:)) ?? .ok
            case "-skill-theirs": skillTheirs = true
            case "-skill-deleted": skillDeleted = true
            case "-skill-already": skillAlready = true
            case "-skill-delete-fails": skillDeleteFails = true
            case "-skill-name": app.configure.skill.name = arguments.next()
            case "-skill-description": app.configure.skill.description = arguments.next()
            case "-skill-text": app.configure.skill.text = arguments.next()?.replacingOccurrences(of: "\\n", with: "\n")
            case "-skill-saves": app.configure.skill.saves = true
            case "-skill-attach": app.configure.skill.attaching = true
            case "-skill-delete": app.configure.skill.deleting = true
            case "-skill-edit-text": app.configure.skill.editsText = true
            case "-skill-names": app.configure.skill.names = true
            case "-skill-roll-back": app.configure.skill.rollsBack = true
            case "-skill-replaces": app.configure.skill.replaces = true
            case "-skill-attach-to": app.configure.skill.attachesTo = arguments.next()
            case "-skill-deletes": app.configure.skill.deletes = true
            case "-skill-describes": app.configure.skill.describes = true
            case "-connector-pick": app.connectors.picking = arguments.next()
            case "-connector-test": app.connectors.tests = true
            case "-connector-delete": app.connectors.asksDelete = true
            case "-connector-sign-in": app.connectors.signsIn = true
            case "-connector-typed": app.connectors.typed = arguments.next()
            case "-enroll": app.connectors.enrolls = arguments.next()
            case "-enroll-cloud": app.connectors.enrollsCloud = true
            case "-runner-revoke": app.connectors.asksRevoke = true
            case "-fake-connectors-refuse": connectorsRefuse = arguments.next().flatMap(DemoConnectors.Refusal.init(rawValue:))
            case "-fake-connector-test": connectorTest = arguments.next().flatMap(DemoConnectors.Test.init(rawValue:)) ?? .ok
            case "-fake-oauth-apps": oauthApps = arguments.next() != "none"
            case "-fake-sign-in-end": signInEnd = arguments.next().flatMap(DemoSignInPresenter.End.init(rawValue:)) ?? .code
            case "-fake-whoami": standingUnread = arguments.next() == "unread"
            case "-terminals-new": app.terminals.picker = true
            case "-terminals-asks": app.terminals.asks = Self.sandboxActs[arguments.next() ?? ""]
            case "-terminals-write": terminalsWrite = arguments.next().flatMap(TerminalsScript.Write.init(rawValue:)) ?? .ok
            case "-workspace-title": app.terminals.workspace.title = arguments.next() ?? ""
            case "-workspace-template": app.terminals.workspace.template = arguments.next()
            case "-workspace-host": app.terminals.workspace.host = arguments.next()
            case "-workspace-pick": app.terminals.workspace.picks = arguments.next().flatMap(NewWorkspacePick.init(rawValue:))
            case "-workspace-creates": app.terminals.workspace.creates = true
            case "-workspace-leaves": app.terminals.workspace.leaves = true
            case "-terminals-keyboard": app.terminals.keyboard = true
            case "-terminals-reconnecting": terminalsLost = true
            case "-sandbox": sandbox = arguments.next().flatMap(DemoComputer.Mode.init(rawValue:)) ?? .running
            case "-sandbox-delete": app.sandbox.deleting = true
            case "-files": files = arguments.next().flatMap(DemoFilesDoor.Mode.init(rawValue:)) ?? .ok
            case "-files-find": app.sandbox.find = arguments.next()
            case "-sandbox-stop": app.sandbox.stops = true
            case "-kept": kept = arguments.next().flatMap(DemoComputer.Kept.init(rawValue:)) ?? .loaded
            case "-kept-restore": restore = arguments.next().flatMap(DemoComputer.Restore.init(rawValue:)) ?? .done
            case "-kept-changes": changes = arguments.next().flatMap(DemoComputer.Changes.init(rawValue:)) ?? .few
            case "-kept-sheet": app.sandbox.kept = arguments.next().flatMap(KeptSheet.init(rawValue:))?.launch
            case "-settings": settings(arguments.next())
            case "-notices": notices = Self.notices[arguments.next() ?? ""] ?? .denied
            case "-passkeys": passkeys = arguments.next().flatMap(DemoPasskeysRead.Mode.init(rawValue:))
            case "-session": if arguments.next() == "ending" { sessionLasts = Self.endingSoon }
            case "-fake-board": board = arguments.next().flatMap(DemoBoard.Mode.init(rawValue:)) ?? .full
            case "-board": app.channels.board = true
            case "-channel-menu": app.channels.channelMenu = true
            case "-thread-menu": app.channels.threadMenu = true
            case "-thread-done": app.channels.marksDone = true
            case "-steps-open": app.channels.stepsOpen = true
            case "-press": pressHeld = arguments.next()
            case "-toast": app.phone.toast = arguments.next()
            case "-toast-action": app.phone.toastAction = arguments.next()
            case "-task-sheet": app.channels.taskSheet = true
            case "-task-press": (app.channels.taskSheet, app.channels.taskPress) = (true, true)
            case "-knowledge": knowledge = arguments.next().flatMap(DemoKnowledge.Mode.init(rawValue:)) ?? .full
            case "-knowledge-save": knowledgeSave = arguments.next().flatMap(DemoKnowledge.Save.init(rawValue:)) ?? .ok
            case "-knowledge-menu": app.knowledge.menu = true
            case "-knowledge-search": app.knowledge.search = arguments.next()
            case "-knowledge-new": app.knowledge.newName = arguments.next()
            case "-knowledge-create": app.knowledge.creates = true
            case "-knowledge-typed": app.knowledge.typed = arguments.next()
            case "-knowledge-saves": app.knowledge.saves = true
            case "-knowledge-delete": app.knowledge.deleting = true
            case "-knowledge-replace": app.knowledge.replaces = true
            case "-knowledge-table-end": app.knowledge.tableScrolled = true
            case "-knowledge-more-fails": knowledgeMoreFails = true
            case "-knowledge-reads-more": app.knowledge.readsMore = true
            case "-knowledge-mode": app.knowledge.mode = arguments.next().flatMap(MarkdownMode.init(rawValue:))
            case "-knowledge-select": app.knowledge.select = arguments.next()
            case "-knowledge-styles": app.knowledge.styles = true
            case "-knowledge-link": app.knowledge.linking = true
            case "-knowledge-edit-menu": app.knowledge.moreMenu = true
            case "-knowledge-history": knowledgeHistory = arguments.next().flatMap(DemoKnowledge.History.init(rawValue:)) ?? .many
            case "-knowledge-restore": app.knowledge.restoreAsked = true
            case "-knowledge-restores": app.knowledge.restores = true
            case "-knowledge-sees-change": app.knowledge.seesChange = true
            case "-knowledge-add-row": app.knowledge.addsRow = true
            case "-knowledge-row": app.knowledge.rowTyped = arguments.next().map { $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init) } ?? []
            case "-knowledge-row-adds": app.knowledge.rowAdds = true
            case "-knowledge-rename": app.knowledge.renameTyped = arguments.next()
            case "-knowledge-renames": app.knowledge.renames = true
            case "-knowledge-read": knowledgeReading = arguments.next().flatMap(DemoKnowledge.Reading.init(rawValue:)) ?? .exact
            default: break
            }
        }
        if fake, recents { app.phone.recents = recentPlaces }
        if home == .quiet { inbox = .empty }
        if !fake { (app.signIn, guided) = (nil, nil) }
    }

    /// `-guided MODE`: the sheet the launch shows, and how the demo server answers it.
    private mutating func guide(_ mode: String?) {
        let claude = ("claude-code", "Claude Code"), codex = ("codex", "Codex CLI")
        let pasted = GuidedSignInScript.pasted
        switch mode {
        case "paste-pasted":
            (app.signIn, guided) = (GuidedSignInLaunch(harness: claude.0, named: claude.1, opened: true, typed: pasted), GuidedSignInScript())
        case "paste-malformed":
            app.signIn = GuidedSignInLaunch(harness: claude.0, named: claude.1, opened: true, typed: GuidedSignInScript.cut, submits: true)
            guided = GuidedSignInScript(code: .malformed)
        case "failed":
            app.signIn = GuidedSignInLaunch(harness: claude.0, named: claude.1, opened: true, typed: pasted, submits: true)
            guided = GuidedSignInScript(code: .refused)
        case "device":
            (app.signIn, guided) = (GuidedSignInLaunch(harness: codex.0, named: codex.1), GuidedSignInScript())
        case "device-waiting":
            (app.signIn, guided) = (GuidedSignInLaunch(harness: codex.0, named: codex.1, opened: true), GuidedSignInScript())
        case "starting":
            (app.signIn, guided) = (GuidedSignInLaunch(harness: claude.0, named: claude.1), GuidedSignInScript(hangs: true))
        default:
            (app.signIn, guided) = (GuidedSignInLaunch(harness: claude.0, named: claude.1), GuidedSignInScript())
        }
    }

    /// `-settings STEP`: Settings opens with Sign out's question up (`asking`), under way (`signing-out`), or pressed as it shows on a
    /// device that will not forget the session (`refused`).
    private mutating func settings(_ step: String?) {
        switch step {
        case "asking": app.phone.settings = SettingsLaunch(signOut: .asking)
        case "signing-out": app.phone.settings = SettingsLaunch(signOut: .underWay)
        case "refused": (app.phone.settings, refusesSignOut) = (SettingsLaunch(signOut: .pressed), true)
        default: break
        }
    }

    /// What `-notices` names: the person's leave, or nil for a build that takes no pushes.
    static let notices: [String: NoticePermission?] = ["on": .allowed, "off": .denied, "not-asked": .notDetermined, "unavailable": nil]

    /// How long `-session ending` leaves of the session: two days and an hour, which the Account page says ends soon.
    static let endingSoon: TimeInterval = 2 * 86_400 + 3600

    /// The searches `-search-recents` lists as made before, newest first.
    /// What `-kept-sheet` names.
    enum KeptSheet: String {
        case keep, point, deleting, restoring

        var launch: KeptLaunch {
            switch self {
            case .keep: .keep
            case .point: .point
            case .deleting: .deleting
            case .restoring: .restoring
            }
        }
    }

    /// What `-refs-files` names, as the demo sandbox's state: running, stopped, starting, or someone else's.
    static let referenceFiles: [String: DemoComputer.Mode] = ["found": .running, "stopped": .stopped, "starting": .starting, "none": .other]

    /// What `-terminals-asks` names.
    static let sandboxActs: [String: CloudTerminalsModel.Act] = ["start": .start, "keep": .keep, "stop-keeping": .stopKeeping]

    static let searches = ["northwind renewal", "release notes", "Ada", "disk alerts", "pricing page"]

    /// The words `-rename-refused` saves.
    static let refusedTitle = "Ship the terminal header today"

    /// `-place NAME`: the place the app opens at, and for `terminal:ID` the terminal the Terminals open.
    private mutating func place(_ name: String?) {
        app.phone.place = name.flatMap(Self.place)
        let terminal = "terminal:"
        app.terminals.opened = name.flatMap { $0.hasPrefix(terminal) ? String($0.dropFirst(terminal.count)) : nil }
    }

    static func place(_ name: String) -> PhoneLaunch.Place? {
        switch name {
        case "home": .destination(.home)
        case "inbox": .destination(.inbox)
        case "terminals": .destination(.terminals)
        case "workspace": .over(.terminals, .newWorkspace)
        case "account": .destination(.account)
        case "settings": .destination(.settings)
        case "newthread": .newThread(inChannelNamed: nil)
        case "search": .destination(.search(channel: nil))
        case "working": .destination(.working)
        case "unread": .destination(.unread)
        case "recent": .destination(.recent)
        case "every-artifact": .destination(.artifacts(thread: nil))
        case "agents": .destination(.agents)
        case _ where name.hasPrefix("agent:"): agent(String(name.dropFirst("agent:".count)))
        case "agent-edit:new": .over(.agents, .agentEdit(nil))
        case "agent-edit:deal": .pages(.agents, [.agent(DemoAgents.Known.deal), .agentEdit(DemoAgents.Known.deal)])
        case _ where name == "configure" || name.hasPrefix("configure:"): configure(String(name.dropFirst("configure".count)))
        case _ where name.hasPrefix("knowledge"): knowledge(name)
        case "environment": .over(.channel(DemoCompany.recordedChannel), .environment(DemoCompany.recordedChannel))
        case "setup": .over(.channel(DemoCompany.recordedChannel), .channelSetup(DemoCompany.recordedChannel))
        case _ where name.hasPrefix("terminal:"): .destination(.terminals)
        default:
            if name.hasPrefix("channel:") { .channel(named: String(name.dropFirst("channel:".count))) }
            else if name.hasPrefix("thread:") { thread(String(name.dropFirst("thread:".count))) }
            else if name.hasPrefix("newthread:") { .newThread(inChannelNamed: String(name.dropFirst("newthread:".count))) }
            else if name.hasPrefix("artifacts:") { .over(.thread(String(name.dropFirst("artifacts:".count))), .artifacts(thread: String(name.dropFirst("artifacts:".count)))) }
            else if name.hasPrefix("artifact:") { artifact(String(name.dropFirst("artifact:".count))) }
            else if let pages = sandboxPages(name) { pages }
            else { nil }
        }
    }

    /// `artifact:THREAD/ID`: an artifact's page over its thread.
    private static func artifact(_ ids: String) -> PhoneLaunch.Place? {
        let parts = ids.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return .over(.thread(parts[0]), .artifact(parts[1]))
    }

    /// `sandbox:THREAD`, `files:THREAD`, `folder:THREAD/PATH`, `file:THREAD/PATH`: a thread's sandbox's pages, each over the one it
    /// is opened from.
    private static func sandboxPages(_ name: String) -> PhoneLaunch.Place? {
        let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let place = parts[1].split(separator: "/", maxSplits: 1).map(String.init)
        guard let thread = place.first else { return nil }
        let root = "/home/dev/workspace"
        let under = place.count > 1 ? root + "/" + place[1] : root
        let pages: [PhoneDestination] = [.sandbox(thread: thread), .threadFiles(thread: thread, folder: nil)]
        switch parts[0] {
        case "sandbox": return .over(.thread(thread), .sandbox(thread: thread))
        case "files": return .pages(.thread(thread), pages)
        case "folder": return .pages(.thread(thread), pages + [.threadFiles(thread: thread, folder: under)])
        case "file": return .pages(.thread(thread), pages + [.threadFile(thread: thread, path: under)])
        case "kept": return .pages(.thread(thread), [.sandbox(thread: thread), .kept(thread: thread)])
        case "kept-changes":
            let point = place.count > 1 ? place[1] : ""
            return .pages(.thread(thread), [.sandbox(thread: thread), .kept(thread: thread), .keptChanges(thread: thread, checkpoint: point)])
        case "diff": return .pages(.thread(thread), pages + [.threadDiff(thread: thread, path: place.count > 1 ? place[1] : "", base: nil)])
        default: return nil
        }
    }

    /// `knowledge`, `knowledge:mine|channel`, `knowledge-folder:PREFIX`, `knowledge-file:ID`, `knowledge-edit:ID`, `knowledge-diff:ID`,
    /// `knowledge-new:PATH`, `knowledge-history:ID`, `knowledge-version:ID`: Knowledge's pages, each over the one it is opened from.
    private static func knowledge(_ name: String) -> PhoneLaunch.Place? {
        let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        let top = PhoneDestination.knowledge(.top(.company))
        let file = PhoneDestination.knowledge(.file(.company, id: arg))
        switch parts[0] {
        case "knowledge" where arg == "mine": return .destination(.knowledge(.top(.mine)))
        case "knowledge" where arg == "channel": return .destination(.knowledge(.top(.channel(DemoCompany.recordedChannel))))
        case "knowledge": return .destination(top)
        case "knowledge-folder": return .over(top, .knowledge(.folder(.company, prefix: arg)))
        case "knowledge-file": return .over(top, file)
        case "knowledge-edit": return .pages(top, [file, .knowledge(.edit(.company, file: arg, path: Self.knowledgePaths[arg] ?? "pricing.md"))])
        case "knowledge-diff":
            let path = Self.knowledgePaths[arg] ?? "pricing.md"
            return .pages(top, [file, .knowledge(.edit(.company, file: arg, path: path)), .knowledge(.diff(file: arg, path: path, from: 4, to: 5))])
        case "knowledge-new": return .over(top, .knowledge(.edit(.company, file: nil, path: arg)))
        case "knowledge-history": return .pages(top, [file, .knowledge(.history(Self.knowledgeNamed(arg)))])
        case "knowledge-version-first":
            let named = Self.knowledgeNamed(arg)
            let shown = KnowledgeVersion(from: 0, to: 1, detail: "Ada Lovelace · 2 Dec", newest: 4, capped: false, restores: true)
            return .pages(top, [file, .knowledge(.history(named)), .knowledge(.version(named, shown))])
        case "knowledge-version", "knowledge-version-capped":
            let named = Self.knowledgeNamed(arg)
            let capped = parts[0] == "knowledge-version-capped"
            let shown = KnowledgeVersion(from: 2, to: 3, detail: "Ada Lovelace · Yesterday", newest: 4, capped: capped, restores: true)
            let version = PhoneDestination.knowledge(.version(named, shown))
            return .pages(top, [file, .knowledge(.history(named)), version])
        default: return nil
        }
    }

    /// A demo file of the company's as the pages over it name it.
    private static func knowledgeNamed(_ id: String) -> KnowledgeFileName {
        KnowledgeFileName(scope: .company, id: id, path: Self.knowledgePaths[id] ?? "pricing.md", protected: id == DemoKnowledge.Known.agents)
    }

    /// The paths of the demo's files a launch opens the editor of.
    static let knowledgePaths = [DemoKnowledge.Known.pricing: "pricing.md", DemoKnowledge.Known.accounts: "accounts.csv", DemoKnowledge.Known.agents: "AGENTS.md", DemoKnowledge.Known.launch: "playbooks/launch.md"]

    /// `agent:NAME`: the Agents page with that agent's page over it.
    private static func agent(_ name: String) -> PhoneLaunch.Place? {
        let known = [
            "release": DemoAgents.Known.release, "chief": DemoAgents.Known.chief, "deal": DemoAgents.Known.deal, "eng": DemoAgents.Known.engLead,
            "court": DemoAgents.Known.court, "scout": DemoAgents.Known.scout, "sweeper": DemoAgents.Known.sweeper, "pricing": DemoAgents.Known.pricing,
            "outreach": DemoAgents.Known.outreach, "close": DemoAgents.Known.close,
        ]
        return .agent(known[name] ?? name)
    }

    /// `configure`, or `configure:PAGE` a page of it over Configure, or `configure:skill:ID` a skill's page over Skills, or a page of a
    /// connector or a machine (``connectorPlace(_:)``).
    private static func configure(_ page: String) -> PhoneLaunch.Place? {
        if let place = skillPlace(page) { return place }
        let skill = ":skill:"
        if page.hasPrefix(skill) { return .over(.configure(.skills), .configure(.skill(String(page.dropFirst(skill.count))))) }
        if let place = connectorPlace(page) { return place }
        if let place = templatePlace(page) { return place }
        let pages: [String: ConfigurePlace] = ["": .home, ":compute": .compute, ":skills": .skills, ":connectors": .connectors]
        guard let place = pages[page] else { return nil }
        return place == .home ? .destination(.configure(.home)) : .over(.configure(.home), .configure(place))
    }

    /// `configure:templates`, `configure:template:SLUG`, `configure:template-new`, `configure:template-change:SLUG`: each over
    /// Configure, and over Templates where it is a page of it.
    private static func templatePlace(_ page: String) -> PhoneLaunch.Place? {
        let parts = page.split(separator: ":").map(String.init)
        let home = PhoneDestination.configure(.home), list = PhoneDestination.configure(.templates)
        switch (parts.first, parts.count) {
        case ("templates", 1): return .over(home, list)
        case ("template-new", 1): return .pages(home, [list, .configure(.newTemplate)])
        case ("template", 2): return .pages(home, [list, .configure(.template(parts[1]))])
        case ("template-change", 2): return .pages(home, [list, .configure(.template(parts[1])), .configure(.templateChange(parts[1]))])
        default: return nil
        }
    }

    /// `configure:new-skill[:personal]`, `configure:skill-text:ID`, `configure:skill-history:ID`, `configure:skill-version:ID:N`.
    private static func skillPlace(_ page: String) -> PhoneLaunch.Place? {
        let parts = page.split(separator: ":").map(String.init)
        switch parts.first {
        case "new-skill": return .over(.configure(.skills), .configure(.newSkill(parts.last == "personal" ? .personal : .company)))
        case "skill-text" where parts.count == 2: return .over(.configure(.skill(parts[1])), .configure(.skillText(parts[1])))
        case "skill-history" where parts.count == 2: return .over(.configure(.skill(parts[1])), .configure(.skillHistory(parts[1])))
        case "skill-version" where parts.count == 3:
            return Int(parts[2]).map { (number: Int) -> PhoneLaunch.Place in .over(.configure(.skillHistory(parts[1])), .configure(.skillVersion(parts[1], version: number))) }
        default: return nil
        }
    }

    /// `configure:connector:ID`, `:edit-connector:ID`, `:catalog`, `:add:PLUGIN`, `:oauth-app:PROVIDER`, `:runner:ID`, `:enroll`: each over
    /// the pages it is reached through.
    private static func connectorPlace(_ page: String) -> PhoneLaunch.Place? {
        let parts = page.split(separator: ":", maxSplits: 1).map(String.init)
        let home = PhoneDestination.configure(.home)
        let connectors = PhoneDestination.configure(.connectors)
        let compute = PhoneDestination.configure(.compute)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "connector": return .pages(home, [connectors, .configure(.connector(arg))])
        case "edit-connector": return .pages(home, [connectors, .configure(.connector(arg)), .configure(.editConnector(arg))])
        case "catalog": return .pages(home, [connectors, .configure(.catalog())])
        case "add": return .pages(home, [connectors, .configure(.catalog()), .configure(.addConnector(arg))])
        case "oauth-app": return .pages(home, [connectors, .configure(.catalog()), .configure(.oauthApp(arg))])
        case "runner": return .pages(home, [compute, .configure(.runner(arg))])
        case "enroll": return .pages(home, [compute, .configure(.enroll)])
        default: return nil
        }
    }

    /// `thread:ID` is a thread; `thread:ID/SUB`, a sub-thread of it pushed over it.
    private static func thread(_ ids: String) -> PhoneLaunch.Place {
        let parts = ids.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return .destination(.thread(ids)) }
        return .subthread(of: parts[0], parts[1])
    }

    /// What the app stands on: the device's own, or with `-fake` the demo on the goldens in the app's bundle. A `-fake` build
    /// without them stops, saying so: the demo never falls back to a real server.
    @MainActor
    public func environment() -> PhoneEnvironment {
        guard fake else { return .live() }
        guard let goldens = DemoGoldens.bundled() else {
            fatalError("-fake needs the recorded goldens in the app's resources: build the demo app with BUNDLE_DEMO=1 ci/bundle")
        }
        return PhoneEnvironment.demo(
            goldens: goldens, health: health, launch: launch, signedOut: signedOut, company: company, inbox: DemoInbox(inbox), scripts: scripts,
            chatLines: chatLines, streamsWords: streamsWords, deskAtRest: deskAtRest, quietFolds: quietFolds, titles: titles,
            device: Device.current(), lasts: sessionLasts, refusesSignOut: refusesSignOut,
            notices: NoNoticeCenter(permission: notices ?? .denied), pushEnvironment: notices == nil ? nil : .development, board: board
        ).environment
    }

    /// What the demo's server is scripted to say, each named by the launch arguments.
    @MainActor private var scripts: [any DemoScript] {
        var scripts: [any DemoScript] = [
            HomeScript(mode: home), DemoAgents(mode: agents), TerminalsScript(mode: terminals, write: terminalsWrite), SignInTickets(refuses: refusesSignIns),
            guided ?? GuidedSignInScript(), DemoArtifacts(mode: artifacts, bytes: artifactBytes), DemoSearch(mode: search),
        ]
        scripts.append(DemoSkills(save: skillSave, theirs: skillTheirs, deletes: skillDeleted, attached: skillAlready, deleteFails: skillDeleteFails))
        scripts.append(DemoConnectors(mode: foundations, refusal: connectorsRefuse, test: connectorTest, oauthApps: oauthApps))
        scripts.append(DemoFoundations(mode: foundations, personal: personalSkills, environment: environments, spend: spend))
        scripts.append(DemoComputer(mode: sandbox, kept: kept, restore: restore, changes: changes))
        scripts.append(DemoKnowledge(mode: knowledge, save: knowledgeSave, history: knowledgeHistory, reading: knowledgeReading, moreFails: knowledgeMoreFails))
        scripts.insert(DemoAgentWrites(mode: agentWrites), at: 0)
        scripts.insert(DemoChannelSetup(mode: setup, write: setupWrite), at: 0)
        scripts.insert(DemoTemplates(mode: templates, write: templatesWrite), at: 0)
        if refuses { scripts.append(InboxRefusals()) }
        if hangsInbox { scripts.append(InboxHangs()) }
        if let newChannel { scripts.append(NewChannelScript(newChannel)) }
        if let hangsReads { scripts.append(HangingReads(hangsReads)) }
        if manyMembers { scripts.append(ManyMembers()) }
        if hangsMembers { scripts.append(HangingMembers()) }
        if refusesThreads { scripts.append(ThreadStartRefusals()) }
        if refusesRenames { scripts.append(ThreadRenameRefusals()) }
        if let passkeys { scripts.append(DemoPasskeysRead(passkeys)) }
        if standingUnread { scripts.insert(UnreadStanding(), at: 0) }
        return scripts
    }

    /// The app composed as the launch asks: with `-fake`, a scripted shell stands on every terminal in place of a runner's door.
    @MainActor
    public func composition() -> PhoneComposition {
        guard fake else { return PhoneComposition(environment: environment(), launch: app) }
        let files = files
        let lost = terminalsLost
        let end = signInEnd
        return PhoneComposition(
            environment: environment(), launch: app, terminalLinks: { _ in DemoTerminalLinks(lost: lost) }, filesDoor: { _ in DemoFilesDoor(mode: files) },
            signInPresenter: { DemoSignInPresenter(end: end) }
        )
    }
}
