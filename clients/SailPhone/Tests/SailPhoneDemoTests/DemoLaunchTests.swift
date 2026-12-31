import SailAPI
import SailPanels
import SailPhoneAgents
import SailPhoneChannels
import SailPhoneComposition
import SailPhoneConfigure
import SailPhoneInbox
import SailPhoneKnowledge
import SailPhoneSession
import SailPhoneSessionDemo
import SailPhoneShell
import SailPhoneTerminals
import Testing
@testable import SailPhoneDemoLaunch

struct DemoLaunchTests {
    @Test func launchArgumentsAreRead() {
        let launch = DemoLaunch(arguments: ["-fake-signed-out", "-address", "a.b", "-continue", "-fake-health", "down", "-place", "channel:infra", "-drawer"])
        #expect(launch.fake && launch.signedOut && launch.app.phone.pressContinue && launch.app.phone.drawer)
        #expect(launch.app.phone.address == "a.b" && launch.health == .down && launch.app.phone.place == .channel(named: "infra"))
        #expect(DemoLaunch(arguments: ["-place", "account"]).app.phone.place == .destination(.account))
        #expect(!DemoLaunch(arguments: []).fake)
    }

    /// A sign-in's sheet that types or sends a code is the demo's alone: without `-fake` the launch asks nothing of it.
    @Test func aGuidedSignInIsLaunchedOnTheRecordedWireAlone() {
        #expect(DemoLaunch(arguments: ["-guided", "paste-malformed"]).app.signIn == nil)
        #expect(DemoLaunch(arguments: ["-guided", "paste-malformed"]).guided == nil)
        let launch = DemoLaunch(arguments: ["-fake", "-guided", "paste-malformed"])
        #expect(launch.app.signIn?.submits == true && launch.guided == GuidedSignInScript(code: .malformed))
    }

    /// The launch's wait as frames show it: the person's read held or failed, and the drawing mark held at a part of its cycle.
    @Test func theLaunchsWaitIsHeldOrFailedAndItsMarkHeld() {
        #expect(DemoLaunch(arguments: ["-fake", "-launch", "hangs"]).launch == .hangs && DemoLaunch(arguments: ["-launch", "down"]).launch == .down)
        #expect(DemoLaunch(arguments: ["-launch", "sideways"]).launch == .reads && DemoLaunch(arguments: []).launch == .reads)
        #expect(DemoLaunch(arguments: ["-mark-held", "0.45"]).app.phone.markHeld == 0.45 && DemoLaunch(arguments: []).app.phone.markHeld == nil)
    }

    /// Settings and Account as frames show them: Sign out's steps, the notifications' permission, the passkeys' read and a session
    /// ending soon.
    @Test func settingsAndAccountAreLaunchedInEachState() {
        #expect(DemoLaunch(arguments: ["-place", "settings"]).app.phone.place == .destination(.settings))
        #expect(DemoLaunch(arguments: ["-settings", "asking"]).app.phone.settings == SettingsLaunch(signOut: .asking))
        #expect(DemoLaunch(arguments: ["-settings", "signing-out"]).app.phone.settings == SettingsLaunch(signOut: .underWay))
        let refused = DemoLaunch(arguments: ["-settings", "refused"])
        #expect(refused.app.phone.settings == SettingsLaunch(signOut: .pressed) && refused.refusesSignOut)
        #expect(DemoLaunch(arguments: ["-notices", "on"]).notices == .allowed && DemoLaunch(arguments: []).notices == .denied)
        #expect(DemoLaunch(arguments: ["-notices", "not-asked"]).notices == .notDetermined && DemoLaunch(arguments: ["-notices", "unavailable"]).notices == nil)
        #expect(DemoLaunch(arguments: ["-passkeys", "loading"]).passkeys == .loading && DemoLaunch(arguments: ["-passkeys", "failed"]).passkeys == .failed)
        #expect(DemoLaunch(arguments: ["-session", "ending"]).sessionLasts < 3 * 86_400 && DemoLaunch(arguments: []).sessionLasts == 30 * 86_400)
    }

    /// A row held down for a frame of its press, by the name its press was given; none held without the flag.
    @Test func theLaunchHoldsTheRowItNamesPressed() {
        #expect(DemoLaunch(arguments: ["-press", "home-channel-app"]).pressHeld == "home-channel-app")
        #expect(DemoLaunch(arguments: []).pressHeld == nil)
    }

    @Test func noArgumentsAskNothingOfTheApp() {
        #expect(DemoLaunch(arguments: ["SailPhoneDemo"]).app == AppLaunch())
    }

    @Test func theLaunchNamesHomeAThreadAndASubthreadOverIt() {
        #expect(DemoLaunch(arguments: ["-place", "home"]).app.phone.place == .destination(.home))
        #expect(DemoLaunch(arguments: ["-place", "thread:a"]).app.phone.place == .destination(.thread("a")))
        #expect(DemoLaunch(arguments: ["-place", "thread:a/b"]).app.phone.place == .subthread(of: "a", "b"))
    }

    @Test func theLaunchNamesConfigureItsPagesAndAnEnvironment() {
        #expect(DemoLaunch(arguments: ["-place", "configure"]).app.phone.place == .destination(.configure(.home)))
        #expect(DemoLaunch(arguments: ["-place", "configure:skills"]).app.phone.place == .over(.configure(.home), .configure(.skills)))
        #expect(DemoLaunch(arguments: ["-place", "configure:compute"]).app.phone.place == .over(.configure(.home), .configure(.compute)))
        #expect(DemoLaunch(arguments: ["-place", "configure:connectors"]).app.phone.place == .over(.configure(.home), .configure(.connectors)))
        #expect(DemoLaunch(arguments: ["-place", "configure:integrations"]).app.phone.place == nil)
        #expect(DemoLaunch(arguments: ["-place", "sandbox:t1"]).app.phone.place == .over(.thread("t1"), .sandbox(thread: "t1")))
        #expect(DemoLaunch(arguments: ["-place", "configure:skill:s1"]).app.phone.place == .over(.configure(.skills), .configure(.skill("s1"))))
        #expect(DemoLaunch(arguments: ["-place", "configure:nowhere"]).app.phone.place == nil)
        #expect(DemoLaunch(arguments: ["-place", "environment"]).app.phone.place == .over(.channel(DemoCompany.recordedChannel), .environment(DemoCompany.recordedChannel)))
        #expect(DemoLaunch(arguments: ["-place", "setup"]).app.phone.place == .over(.channel(DemoCompany.recordedChannel), .channelSetup(DemoCompany.recordedChannel)))
        let setup = DemoLaunch(arguments: ["-fake-setup", "template", "-setup-write", "hangs", "-setup-pick", "skill", "-setup-assign", "data"])
        #expect(setup.setup == .template && setup.setupWrite == .hangs && setup.app.configure.setup.picks == "skill" && setup.app.configure.setup.assigns == "data")
        let launch = DemoLaunch(arguments: ["-fake", "-fake-foundations", "empty", "-fake-environment", "not-set-up", "-fake-spend", "open", "-configure-find", "tax", "-configure-pause-all"])
        #expect(launch.foundations == .empty && launch.environments == .notSetUp && launch.spend == .open)
        #expect(launch.app.configure == ConfigureLaunch(finding: "tax", pausesAll: true))
        #expect(DemoLaunch(arguments: ["-fake"]).spend == .recorded, "the person's spend is as recorded unless asked")
    }

    @Test func theLaunchNamesAThreadAndANewThread() {
        #expect(DemoLaunch(arguments: ["-fake", "-place", "thread:abc"]).app.phone.place == .destination(.thread("abc")))
        #expect(DemoLaunch(arguments: ["-place", "newthread"]).app.phone.place == .newThread(inChannelNamed: nil))
        #expect(DemoLaunch(arguments: ["-place", "newthread:infra"]).app.phone.place == .newThread(inChannelNamed: "infra"))
        #expect(DemoLaunch(arguments: ["-place", "channel:infra"]).app.phone.place == .channel(named: "infra"))
    }

    @Test func theLaunchOpensANewThreadsChooserSendsItsWordsAndRefusesIt() {
        let launch = DemoLaunch(arguments: ["-fake", "-place", "newthread:app", "-newthread-choose", "agent", "-newthread-send", "Hello", "-newthread-refuses"])
        #expect(launch.app.channels.newThreadChoosing == "agent")
        #expect(launch.app.channels.newThreadSends == "Hello")
        #expect(launch.refusesThreads && !launch.refuses)
    }

    @Test func theLaunchOpensARenameHoldsAThreadUntitledAndRefusesIt() {
        let open = DemoLaunch(arguments: ["-fake", "-rename"])
        #expect(open.app.channels.rename == .open && !open.refusesRenames && open.titles.isEmpty)
        let untitled = DemoLaunch(arguments: ["-fake", "-rename-untitled"])
        #expect(untitled.app.channels.rename == .open && untitled.titles == [DemoThreads.Known.launchChecklist: ""])
        let refused = DemoLaunch(arguments: ["-fake", "-rename-refused"])
        #expect(refused.app.channels.rename == .save(DemoLaunch.refusedTitle) && refused.refusesRenames)
        #expect(DemoLaunch(arguments: ["-fake"]).app.channels.rename == nil)
    }

    @Test func theLaunchAsksForALongThreadAndStreamedWords() {
        let launch = DemoLaunch(arguments: ["-fake", "-chat-lines", "5000", "-fake-stream"])
        #expect(launch.chatLines == 5_000 && launch.streamsWords && !launch.deskAtRest)
        #expect(DemoLaunch(arguments: ["-fake", "-desk-quiet"]).deskAtRest && DemoLaunch(arguments: ["-fake", "-desk-idle"]).deskAtRest)
        #expect(!DemoLaunch(arguments: ["-fake", "-desk-quiet"]).quietFolds)
        let folded = DemoLaunch(arguments: ["-fake", "-desk-folded"])
        #expect(folded.deskAtRest && folded.quietFolds)
    }

    @Test func aTerminalPlaceOpensTerminalsAtThatTerminal() {
        let launch = DemoLaunch(arguments: ["-fake", "-place", "terminal:app-shell", "-terminals-keyboard"])
        #expect(launch.app.phone.place == .destination(.terminals))
        #expect(launch.app.terminals == TerminalsLaunch(opened: "app-shell", keyboard: true))
        #expect(DemoLaunch(arguments: ["-fake", "-terminals-new", "-terminals-one"]).app.terminals == TerminalsLaunch(picker: true))
        #expect(DemoLaunch(arguments: ["-fake", "-terminals-one"]).terminals == .one)
        let refused = DemoLaunch(arguments: ["-fake", "-terminals-asks", "stop-keeping", "-terminals-write", "refused"])
        #expect(refused.app.terminals.asks == .stopKeeping && refused.terminalsWrite == .refused)
    }

    @Test func aNewWorkspacesFormIsLaunchedFilledPickingAndPressed() {
        let launch = DemoLaunch(arguments: [
            "-place", "workspace", "-workspace-title", "Billing", "-workspace-template", "data", "-workspace-host", "run_demo_1", "-workspace-pick", "host",
            "-workspace-creates", "-workspace-leaves",
        ])
        #expect(launch.app.phone.place == .over(.terminals, .newWorkspace))
        let form = launch.app.terminals.workspace
        #expect(form.title == "Billing" && form.template == "data" && form.host == "run_demo_1" && form.picks == .host && form.creates && form.leaves)
        #expect(DemoLaunch(arguments: []).app.terminals.workspace == NewWorkspaceLaunch())
    }

    @Test func theLaunchLeavesWhatThePersonMayDoUnread() {
        #expect(DemoLaunch(arguments: ["-fake", "-fake-whoami", "unread"]).standingUnread && !DemoLaunch(arguments: ["-fake"]).standingUnread)
    }

    @Test func theLaunchNamesTheInboxsTabAndWhetherToOpen() {
        let launch = DemoLaunch(arguments: ["-fake", "-inbox-tab", "done", "-inbox-open", "-fake-inbox", "empty"])
        #expect(launch.app.inbox == InboxLaunch(tab: .done, opensFirst: true) && launch.inbox == .empty)
        #expect(DemoLaunch(arguments: []).app.inbox == DemoLaunch(arguments: ["-inbox-tab", "nonsense"]).app.inbox)
        let acting = DemoLaunch(arguments: ["-fake", "-inbox-press", "-inbox-edit", "-inbox-refuses"])
        #expect(acting.app.inbox == InboxLaunch(pressesFirst: true, editsFirst: true) && acting.refuses && !DemoLaunch(arguments: []).refuses)
    }

    @Test func theLaunchOpensNewChannelTypedAndCreatingAndHoldsWhatTheServerAnswers() {
        #expect(DemoLaunch(arguments: ["-fake", "-newchannel"]).app.channels.newChannel == NewChannelLaunch())
        let creating = DemoLaunch(arguments: ["-fake", "-newchannel-name", "launch", "-newchannel-create", "-newchannel-hangs"])
        #expect(creating.app.channels.newChannel == NewChannelLaunch(typed: "launch", creates: true) && creating.newChannel == .hangs)
        #expect(DemoLaunch(arguments: ["-fake", "-newchannel-refuses"]).newChannel == .refuses)
        #expect(DemoLaunch(arguments: ["-fake", "-newchannel-invalid"]).newChannel == .invalid)
        #expect(DemoLaunch(arguments: ["-fake"]).app.channels.newChannel == nil && DemoLaunch(arguments: ["-fake"]).newChannel == nil)
        #expect(DemoLaunch(arguments: ["-fake", "-reads-hang", "thread"]).hangsReads == .thread)
        let answering = DemoLaunch(arguments: ["-fake", "-inbox-answer", "-inbox-hangs"])
        #expect(answering.app.inbox == InboxLaunch(answersFirst: true) && answering.hangsInbox)
    }

    /// What changed since a kept point, its page over Kept, and the points live.
    @Test func theLaunchNamesWhatChangedSinceAPointAndItsPage() {
        let launch = DemoLaunch(arguments: ["-fake", "-kept", "live", "-kept-changes", "truncated", "-place", "kept-changes:t1/cp_demo_1"])
        #expect(launch.kept == .live && launch.changes == .truncated)
        let pages: [PhoneDestination] = [.sandbox(thread: "t1"), .kept(thread: "t1"), .keptChanges(thread: "t1", checkpoint: "cp_demo_1")]
        #expect(launch.app.phone.place == .pages(.thread("t1"), pages))
        #expect(DemoLaunch(arguments: ["-fake"]).changes == .few && DemoLaunch(arguments: ["-kept-changes", "nonsense"]).changes == .few)
    }

    /// Knowledge's pages, each over the one it opens from, and the states a launch asks of them.
    @Test func theLaunchNamesAnAgentsEditPageAndItsStates() {
        #expect(DemoLaunch(arguments: ["-place", "agent-edit:new"]).app.phone.place == .over(.agents, .agentEdit(nil)))
        let deal = DemoAgents.Known.deal
        #expect(DemoLaunch(arguments: ["-place", "agent-edit:deal"]).app.phone.place == .pages(.agents, [.agent(deal), .agentEdit(deal)]))
        let launch = DemoLaunch(arguments: [
            "-fake-agent-writes", "bad-cron", "-agent-form-fill", "-agent-form-save", "-agent-form-trigger", "cron", "-agent-form-cron", "99 99 * * *",
            "-agent-form-pick", "asks", "-agent-form-advanced", "-agent-form-delete", "-agent-form-conflict",
        ])
        var form = AgentFormLaunch()
        form.fills = true
        form.saves = true
        form.trigger = "cron"
        form.cron = "99 99 * * *"
        form.pick = "asks"
        form.advanced = true
        form.asksDelete = true
        form.conflicts = true
        #expect(launch.agentWrites == .badCron && launch.app.agents.form == form)
        let more = DemoLaunch(arguments: [
            "-agent-form-open-trigger", "trg_demo_schedule", "-agent-form-add-trigger", "-agent-form-no-address", "-agent-form-field", "dailyBudget",
            "-agent-form-typed", "0",
        ]).app.agents.form
        #expect(more.opensTrigger == "trg_demo_schedule" && more.addsTrigger && more.hidesAddress && more.field == "dailyBudget" && more.typed == "0")
        #expect(DemoLaunch(arguments: []).agentWrites == .ok && DemoLaunch(arguments: []).app.agents.form == AgentFormLaunch())
    }

    @Test func theLaunchNamesKnowledgesPagesAndTheirStates() {
        let top = PhoneDestination.knowledge(.top(.company))
        let file = PhoneDestination.knowledge(.file(.company, id: DemoKnowledge.Known.pricing))
        #expect(DemoLaunch(arguments: ["-place", "knowledge"]).app.phone.place == .destination(top))
        #expect(DemoLaunch(arguments: ["-place", "knowledge:mine"]).app.phone.place == .destination(.knowledge(.top(.mine))))
        #expect(DemoLaunch(arguments: ["-place", "knowledge-file:knw_demo_pricing"]).app.phone.place == .over(top, file))
        let edit = PhoneDestination.knowledge(.edit(.company, file: DemoKnowledge.Known.pricing, path: "pricing.md"))
        #expect(DemoLaunch(arguments: ["-place", "knowledge-edit:knw_demo_pricing"]).app.phone.place == .pages(top, [file, edit]))
        let launch = DemoLaunch(arguments: ["-fake", "-knowledge", "empty", "-knowledge-save", "conflict", "-knowledge-typed", "x", "-knowledge-saves", "-knowledge-menu"])
        #expect(launch.knowledge == .empty && launch.knowledgeSave == .conflict)
        #expect(launch.app.knowledge == KnowledgeLaunch(menu: true, typed: "x", saves: true))
        let editor = DemoLaunch(arguments: ["-knowledge-mode", "text", "-knowledge-select", "seat|", "-knowledge-styles", "-knowledge-link", "-knowledge-edit-menu"]).app.knowledge
        #expect(editor.mode == .text && editor.select == "seat|" && editor.styles && editor.linking && editor.moreMenu)
        let named = KnowledgeFileName(scope: .company, id: DemoKnowledge.Known.pricing, path: "pricing.md", protected: false)
        let history = PhoneDestination.knowledge(.history(named))
        #expect(DemoLaunch(arguments: ["-place", "knowledge-history:knw_demo_pricing"]).app.phone.place == .pages(top, [file, history]))
        let shown = KnowledgeVersion(from: 2, to: 3, detail: "Ada Lovelace · Yesterday", newest: 4, capped: false, restores: true)
        let version = PhoneDestination.knowledge(.version(named, shown))
        #expect(DemoLaunch(arguments: ["-place", "knowledge-version:knw_demo_pricing"]).app.phone.place == .pages(top, [file, history, version]))
        let restoring = DemoLaunch(arguments: ["-knowledge-history", "loading", "-knowledge-restore", "-knowledge-restores"])
        #expect(restoring.knowledgeHistory == .loading && restoring.app.knowledge.restoreAsked && restoring.app.knowledge.restores)
        let row = DemoLaunch(arguments: ["-knowledge-add-row", "-knowledge-row", "Initech|Ada|", "-knowledge-row-adds"]).app.knowledge
        #expect(row.addsRow && row.rowTyped == ["Initech", "Ada", ""] && row.rowAdds)
        let rename = DemoLaunch(arguments: ["-knowledge-rename", "pricing-2025", "-knowledge-renames"]).app.knowledge
        #expect(rename.renameTyped == "pricing-2025" && rename.renames)
        #expect(DemoLaunch(arguments: ["-knowledge-read", "windowed"]).knowledgeReading == .windowed)
    }

    @Test func theLaunchAsksTheChannelsScreensForTheirStates() {
        let launch = DemoLaunch(arguments: ["-fake", "-home-scrolled", "-members", "-draft", "@cl"])
        #expect(launch.app.channels == ChannelsLaunch(homeScrolled: true, members: true, draft: "@cl"))
        #expect(DemoLaunch(arguments: ["-fake", "-channel-earlier"]).app.channels == ChannelsLaunch(earlierOpen: true))
        #expect(DemoLaunch(arguments: ["-fake", "-members-large"]).app.channels == ChannelsLaunch(members: true, membersLarge: true))
    }

    /// The `@` list's files are the demo sandbox's, found through the files the app reaches: a launch names its sandbox's state.
    @Test func theAtListsFilesAreTheDemoSandboxesAsALaunchNamesIt() {
        let named = ["found", "stopped", "starting", "none"].map { DemoLaunch(arguments: ["-fake", "-refs-files", $0]).sandbox }
        #expect(named == [.running, .stopped, .starting, .other])
        #expect(DemoLaunch(arguments: ["-fake", "-sandbox", "stopped"]).sandbox == .stopped)
        let delete = DemoLaunch(arguments: ["-fake", "-sandbox-delete", "-sandbox-stop"]).app.sandbox
        #expect(delete.deleting && delete.stops)
    }

    @Test func theSearchTabOpensFocusedOnlyWhenAsked() {
        #expect(DemoLaunch(arguments: ["-fake", "-search-focus"]).app.channels.searchFocused)
        #expect(!DemoLaunch(arguments: ["-fake"]).app.channels.searchFocused)
    }

    @Test func recentsAreTheDemosAndOnlyOnTheRecordedWire() {
        #expect(DemoLaunch(arguments: ["-fake-recents", "-fake"]).app.phone.recents == DemoRecents.places)
        #expect(DemoLaunch(arguments: ["-fake-recents"]).app.phone.recents.isEmpty)
        #expect(DemoLaunch(arguments: ["-fake", "-fake-recents-many"]).app.phone.recents == DemoRecents.many)
        #expect(DemoLaunch(arguments: ["-fake", "-fake-recents-few"]).app.phone.recents.map(\.place) == DemoRecents.places.prefix(2).map(\.place))
        #expect(DemoRecents.many.count > DemoRecents.places.count + 1)
    }

    @Test func theLaunchNamesASkillsPagesAndWhatTheyOpenWith() {
        #expect(DemoLaunch(arguments: ["-place", "configure:new-skill"]).app.phone.place == .over(.configure(.skills), .configure(.newSkill(.company))))
        #expect(DemoLaunch(arguments: ["-place", "configure:new-skill:personal"]).app.phone.place == .over(.configure(.skills), .configure(.newSkill(.personal))))
        #expect(DemoLaunch(arguments: ["-place", "configure:skill-text:s1"]).app.phone.place == .over(.configure(.skill("s1")), .configure(.skillText("s1"))))
        #expect(DemoLaunch(arguments: ["-place", "configure:skill-history:s1"]).app.phone.place == .over(.configure(.skill("s1")), .configure(.skillHistory("s1"))))
        #expect(DemoLaunch(arguments: ["-place", "configure:skill-version:s1:2"]).app.phone.place == .over(.configure(.skillHistory("s1")), .configure(.skillVersion("s1", version: 2))))
        #expect(DemoLaunch(arguments: ["-place", "configure:skill-version:s1:x"]).app.phone.place == nil)
        let arguments = [
            "-fake", "-skill-save", "slug-taken", "-skill-theirs", "-skill-name", "N", "-skill-description", "D", "-skill-text", "a\\nb", "-skill-saves",
            "-skill-attach", "-skill-delete", "-skill-edit-text", "-skill-names", "-skill-roll-back", "-skill-replaces",
        ]
        let launch = DemoLaunch(arguments: arguments)
        #expect(launch.skillSave == .slugTaken && launch.skillTheirs)
        let meddled = DemoLaunch(arguments: ["-fake", "-skill-deleted", "-skill-already", "-skill-delete-fails"])
        #expect(meddled.skillDeleted && meddled.skillAlready && meddled.skillDeleteFails)
        let acts = DemoLaunch(arguments: ["-fake", "-skill-attach-to", "c1", "-skill-deletes", "-skill-describes"]).app.configure.skill
        #expect(acts.attachesTo == "c1" && acts.deletes && acts.describes)
        let skill = launch.app.configure.skill
        #expect(skill.name == "N" && skill.description == "D" && skill.text == "a\nb")
        #expect(skill.saves && skill.attaching && skill.deleting && skill.editsText && skill.names && skill.rollsBack && skill.replaces)
        #expect(DemoLaunch(arguments: ["-fake"]).skillSave == .ok)
    }
}
