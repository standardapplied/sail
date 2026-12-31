import SailAPI
import SailControls
import SailLook
import SailPanels
import SwiftUI

/// What the SwiftUI shell asks of the app: each a person's choice, which the app carries out through the same paths as its menus.
@MainActor
package protocol ShellActions: AnyObject {
    /// A destination chosen on the rail.
    func choose(destination: Destination)
    /// The company's tile: the work shown.
    func showCompany()
    /// An item of the account's menu.
    func account(_ item: UserMenuContent.Item)
    /// A theme chosen in the account's menu.
    func theme(_ appearance: Appearance)
    /// Name this company, in Home's title: Settings' Company, its name typed over.
    func nameCompany()
    /// The band's Back, Forward and sidebar toggle.
    func back()
    func forward()
    func sidebar()
    /// The band's search field pressed: it becomes the jump field.
    func search()
}

/// The app's actions as the views it owns hold them: weakly, so the window's SwiftUI views keep no app alive that owns the window.
@MainActor
final class WeakActions: ShellActions {
    private weak var target: (any ShellActions)?

    init(_ target: any ShellActions) {
        self.target = target
    }

    func choose(destination: Destination) {
        target?.choose(destination: destination)
    }

    func showCompany() {
        target?.showCompany()
    }

    func account(_ item: UserMenuContent.Item) {
        target?.account(item)
    }

    func theme(_ appearance: Appearance) {
        target?.theme(appearance)
    }

    func nameCompany() {
        target?.nameCompany()
    }

    func back() {
        target?.back()
    }

    func forward() {
        target?.forward()
    }

    func sidebar() {
        target?.sidebar()
    }

    func search() {
        target?.search()
    }
}

/// The accessibility identifiers the drive finds the shell's controls by: never their place or their words.
package enum ShellIDs {
    package static let company = "rail.company", account = "rail.account"
    package static let sidebar = "band.sidebar", back = "band.back", forward = "band.forward", search = "band.search"
    package static let channelsPanel = "panel.channels", channelsHead = "panel.channels.head", terminalsPanel = "panel.terminals", inboxPanel = "panel.inbox", sidePanelDivider = "panel.divider"
    /// Home's side panel's title, the company's name.
    package static let homeTitle = "panel.home.title"
    /// Settings: its sidebar, the search field in it, the line saying nothing matches, its page, and Back and Forward in the page's head.
    package static let settingsSidebar = "settings.sidebar", settingsSearch = "settings.search", settingsNoMatch = "settings.noMatch"
    package static let configureSurface = "configure.page", settingsBack = "settings.back", settingsForward = "settings.forward"
    /// Configure ▸ Company's name, the field it is typed in, Rename, Choose image and Remove.
    package static let companyName = "configure.company.name", companyNameField = "configure.company.field", companyRename = "configure.company.rename"
    package static let companyChooseLogo = "configure.company.chooseLogo", companyRemoveLogo = "configure.company.removeLogo"
    /// The Inbox's panel's quiet line in place of its rows or after them: Try again, Show more.
    package static let inboxNote = "panel.inbox.note"
    /// Tasks' board, its line saying a later read failed, and its Show more.
    package static let tasks = "tasks.board", tasksNote = "tasks.note", tasksMore = "tasks.more", tasksLoader = "tasks.loader"
    package static let newThread = "panel.newThread", nameCompany = "panel.nameCompany"
    /// The Account page's Sign out, its control plane's row, Sign in again, the banner under it and its Try again, and Theme.
    package static let accountSignOut = "account.signOut", accountPlane = "account.plane"
    package static let accountSignInAgain = "account.signInAgain", accountBanner = "account.banner", accountTryAgain = "account.tryAgain"
    package static let accountTheme = "account.theme", menuTheme = "rail.account.theme"
    package static let accountTerminalSound = "account.terminal-sound", accountTerminalNotices = "account.terminal-notices"

    /// A row of the Account's Passkeys or Keys, by its id (a key's harness and name a dot apart), its Add key or Replace, and its
    /// Remove.
    package static func accountRow(_ id: String) -> String {
        "account.row." + accountPart(id)
    }

    package static func accountStore(_ id: String) -> String {
        "account.store." + accountPart(id)
    }

    package static func accountRemove(_ id: String) -> String {
        "account.remove." + accountPart(id)
    }

    private static func accountPart(_ id: String) -> String {
        id.replacingOccurrences(of: "\u{1F}", with: ".")
    }

    package static func destination(_ destination: Destination) -> String {
        "rail.\(destination.rawValue)"
    }

    /// A page's row in Settings' sidebar.
    package static func settingsPage(_ page: ConfigurePage) -> String {
        "settings.page.\(page.rawValue)"
    }

    /// A row of a Configure page's list, by what it lists' id, and the line saying a later read of the page failed.
    package static func configureRow(_ page: ConfigurePage, _ id: String) -> String {
        "configure.\(page.rawValue).\(id)"
    }

    package static func configureNote(_ page: ConfigurePage) -> String {
        "configure.\(page.rawValue).note"
    }

    /// The skeleton of a Configure page's list while it is read.
    package static func configureLoader(_ page: ConfigurePage) -> String {
        "configure.\(page.rawValue).loader"
    }

    /// The button at a Configure page's head's end that opens its form for a new thing.
    package static func configureAdd(_ page: ConfigurePage) -> String {
        "configure.\(page.rawValue).add"
    }

    /// A machine's page: a fact's row by its title's place, Revoke, and why the last revoke was refused.
    package static let configureMachineFacts = "configure.machine.facts", configureRevoke = "configure.machine.revoke", configureRevokeRefusal = "configure.machine.refusal"
    /// The enrolment's form: its kind, its name; and the page that shows its token once: the token, the address, Done.
    package static let enrollKind = "configure.enroll.kind", enrollName = "configure.enroll.name"
    package static let enrollToken = "configure.enroll.token", enrollAddress = "configure.enroll.address", enrollCommand = "configure.enroll.command"

    /// The page opened over a Configure page's list (an agent's, a skill's, a machine's, a form), and its crumb back to the list.
    package static func configureOpened(_ page: ConfigurePage) -> String {
        "configure.\(page.rawValue).opened"
    }

    package static let configureCrumb = "configure.crumb", configureEdited = "configure.crumb.edited"
    /// A skill's page: its Markdown and its version line.
    package static let configureSkillContent = "configure.skill.content", configureSkillVersion = "configure.skill.version"
    /// Agents: the company's line, Pause all agents and Resume all, the day's spend, and a capped group's Show all.
    package static let configureRunning = "configure.agents.running", configureSpend = "configure.agents.spend"
    package static let configurePauseAll = "configure.agents.pauseAll", configureResumeAll = "configure.agents.resumeAll"
    package static let configureHoldRefusal = "configure.agents.holdRefusal"

    package static func configureShowAll(_ group: String) -> String {
        "configure.agents.showAll.\(group)"
    }

    /// An agent's page: where it stands, its acts, why Run now is not offered, the server's refusal, its Now, Schedule and Spend, its
    /// runs, their skeleton and Show more runs.
    package static let configureAgentStanding = "configure.agent.standing", configureAgentBlocked = "configure.agent.blocked"
    package static let configureAgentRefusal = "configure.agent.refusal", configureAgentNow = "configure.agent.now"
    package static let configureAgentSchedule = "configure.agent.schedule", configureAgentSpend = "configure.agent.spend"
    package static let configureAgentRunsLoader = "configure.agent.runs.loader", configureAgentMoreRuns = "configure.agent.moreRuns"
    /// The skeleton of an agent's page while the agents are read.
    package static let configureAgentLoader = "configure.agent.loader"

    package static func configureAgentAct(_ act: String) -> String {
        "configure.agent.act.\(act)"
    }

    package static func configureAgentRun(_ id: String) -> String {
        "configure.agent.run.\(id)"
    }

    /// The skeleton of an Account section's rows while they are read.
    package static func accountLoader(_ section: String) -> String {
        "account.loader.\(section)"
    }

    /// This Mac's terminal of session `session` in Terminals' canvas, alone or one of a split's.
    package static func shownTerminal(_ session: String) -> String {
        "terminals.terminal.\(session)"
    }

    /// The shown split's divider at this place among its dividers (its layout's, depth first).
    package static func splitDivider(_ index: Int) -> String {
        "terminals.split.divider.\(index)"
    }

    package static func channel(_ id: String) -> String {
        "panel.channel.\(id)"
    }

    /// A channel row's chevron, which opens or closes its threads.
    package static func channelDisclosure(_ id: String) -> String {
        "panel.channel.disclosure.\(id)"
    }

    /// A thread's row under its channel in Home's side panel, by its row's id.
    package static func thread(_ id: String) -> String {
        "panel.thread.\(id)"
    }

    /// A thread row's chevron, which shows its sub-threads or puts them away.
    package static func threadDisclosure(_ id: String) -> String {
        "panel.thread.disclosure.\(id)"
    }

    /// An item's row in the Inbox's side panel, by its id.
    package static func inboxTab(_ tab: InboxTab) -> String {
        "panel.inbox.tab.\(tab.rawValue)"
    }

    package static func inboxItem(_ id: String) -> String {
        "panel.inbox.item.\(id)"
    }

    /// What became of a write of item `id`, under its row, with Discard or Ask again.
    package static func inboxNote(_ id: String) -> String {
        "panel.inbox.note.\(id)"
    }

    /// A card of Tasks' board, by its thread's id, and what became of a write of it, under it.
    package static func task(_ id: String) -> String {
        "tasks.card.\(id)"
    }

    package static func taskNote(_ id: String) -> String {
        "tasks.card.note.\(id)"
    }

    package static func terminal(_ session: String) -> String {
        "panel.terminal.\(session)"
    }

    /// A section's head of Terminals' side panel, by its section ("mac", "cloud"), which folds it; and the Cloud's one line.
    package static func terminalsSection(_ section: String) -> String {
        "panel.terminals.\(section)"
    }

    package static let cloudNote = "panel.cloud.note"
    /// Why a folder chosen for a new terminal made none, the one line under This Mac's rows.
    package static let macNote = "panel.mac.note"
    /// The rows of the menu This Mac's `+` opens: New terminal, New terminal in folder…
    package static let newTerminalItem = TerminalsPanelModel.NewItem.terminal.rawValue, newTerminalInFolderItem = TerminalsPanelModel.NewItem.inFolder.rawValue

    /// A Cloud thread's sub-head in Terminals' side panel, by its thread.
    package static func cloudThread(_ thread: String) -> String {
        "panel.cloud.thread.\(thread)"
    }

    /// A stopped sandbox's Start at its sub-head's end, and why the last thing asked of a sandbox did not take, under it, whose
    /// Dismiss is its own with `.dismiss` after it.
    package static func cloudStart(_ thread: String) -> String {
        "panel.cloud.start.\(thread)"
    }

    package static func cloudRefusal(_ thread: String) -> String {
        "panel.cloud.refusal.\(thread)"
    }

    /// A Cloud session's row, by its id in the list.
    package static func cloudTerminal(_ row: String) -> String {
        "panel.cloud.\(row)"
    }

    /// The element under `root` (a window) whose identifier is `id`, as VoiceOver finds it. SwiftUI makes its views' elements only
    /// for an assistive app, which says so as VoiceOver does (``assistive``) before it asks.
    package static func element(_ id: String, in root: AnyObject) -> AnyObject? {
        find(id, in: root, depth: 0)
    }

    /// What an assistive app sets on the application, as VoiceOver does.
    package static let assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")

    private static func find(_ id: String, in node: AnyObject, depth: Int) -> AnyObject? {
        guard depth < 64 else { return nil }
        if node.accessibilityIdentifier?() == id { return node }
        for child in node.accessibilityChildren?() ?? [] {
            if let found = find(id, in: child as AnyObject, depth: depth + 1) { return found }
        }
        return nil
    }
}

/// The window's content under the band (DESIGN-SYSTEM.md section 4): the rail at the leading side on the chrome, with no line, and
/// beside it one card holding the destination's side panel and its main surface, `main`: the AppKit panes, hosted. It reads the
/// shell's model alone, and each part of it only the values it shows.
package struct ShellView<Main: View>: View {
    let shell: ShellModel
    let channels: ChannelsPanelModel
    let terminals: TerminalsPanelModel
    let inbox: InboxPanelModel
    let actions: any ShellActions
    let mono: MonoFaces
    let main: Main

    package init(
        shell: ShellModel, channels: ChannelsPanelModel, terminals: TerminalsPanelModel, inbox: InboxPanelModel, actions: any ShellActions,
        mono: MonoFaces, @ViewBuilder main: () -> Main
    ) {
        self.shell = shell
        self.channels = channels
        self.terminals = terminals
        self.inbox = inbox
        self.actions = actions
        self.mono = mono
        self.main = main()
    }

    package var body: some View {
        HStack(spacing: 0) {
            RailView(shell: shell, actions: actions)
            Card(shell: shell, channels: channels, terminals: terminals, inbox: inbox, actions: actions, main: main)
        }
        .background(Chrome())
        .environment(\.look, shell.look)
        .environment(\.mono, mono)
    }
}

/// The chrome the rail and the band stand on, reaching under the band.
private struct Chrome: View {
    @Environment(\.look) private var look

    var body: some View {
        Color(look.chrome).ignoresSafeArea()
    }
}

/// The card on the chrome: every corner rounded at a panel's corner, its edge a hairline all round, the chrome showing a hairline
/// wide past its trailing and bottom sides, so it reads as one card standing on the chrome and not as the window's own ground. In
/// it the side panel, where the destination lays one and it is
/// not put away, then the main surface; the side panel gives way, down to its least, before the main surface goes under its own.
/// Every side panel stands all the time, the ones not shown closed to no width, so each keeps where it was scrolled and what it held.
/// Each part is clipped to the corner where it stands, never the card as a whole: a clip over the whole card hosts the AppKit main
/// surface in a container SwiftUI sizes as the main surface but places at the card's corner, so a drag over the main surface's
/// trailing strip as wide as the side panel (where Files stand) found no view to take it, AppKit's drag search stopping at that
/// container's edge.
private struct Card<Main: View>: View {
    let shell: ShellModel
    let channels: ChannelsPanelModel
    let terminals: TerminalsPanelModel
    let inbox: InboxPanelModel
    let actions: any ShellActions
    let main: Main
    @Environment(\.look) private var look

    var body: some View {
        GeometryReader { card in
            let width = sideWidth(in: Double(card.size.width)), shown = shell.showsSidePanel ? shell.chosen : nil
            let standing = shell.chosen?.hasSidePanel == true ? shell.chosen : nil, hidden = shown == nil, reduced = Motion.shared.reduced
            HStack(spacing: 0) {
                ZStack(alignment: .leading) {
                    ChannelsPanel(shell: shell, panel: channels, actions: actions).standing(standing == .home, live: shown == .home, width: width)
                    InboxPanel(panel: inbox).standing(standing == .inbox, live: shown == .inbox, width: width)
                    TerminalsPanel(panel: terminals).standing(standing == .terminals, live: shown == .terminals, width: width)
                }
                .frame(width: width, alignment: .leading)
                .overlay(alignment: .trailing) {
                    if standing != nil {
                        Hairline(.down)
                        SidePanelDivider(shell: shell).allowsHitTesting(!hidden)
                    }
                }
                .offset(x: hidden && !reduced ? -width : 0)
                .opacity(hidden && reduced ? 0 : 1)
                .animation(KitMotion.of(Leg.of(.sidePanel, .pane, entering: !hidden, toward: -1, width: width, reduced: reduced)), value: shell.sidePanelHidden)
                .frame(width: width, alignment: .leading)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: Look.Corner.panel, bottomLeadingRadius: Look.Corner.panel))
                .frame(width: hidden ? 0 : width, alignment: .leading)
                .zIndex(1)
                main.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(MainEdge(corner: hidden ? Look.Corner.panel : 0, reach: hidden ? 0 : width))
            }
        }
        .background(RoundedRectangle(cornerRadius: Look.Corner.panel).fill(Color(look.surface)))
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.panel).strokeBorder(Color(look.separator), lineWidth: Look.hairline))
        .padding([.trailing, .bottom], Look.hairline)
    }

    /// The side panel's width in a card `width` wide: as dragged, less where the main surface would go under its least, never
    /// under the panel's own least.
    private func sideWidth(in width: Double) -> Double {
        max(ShellModel.sidePanelSpan.least, min(shell.sidePanelWidth, width - ChannelsView.least))
    }
}

private extension View {
    /// A side panel `width` wide, drawn where it is its destination's (`shown`), else kept as it is but hidden; `live` while it shows
    /// and is not put away, else out of reach of the pointer, the keys and VoiceOver: no hit lands on it, and, disabled, its rows'
    /// right-click menus watch for none and a menu open from one closes. One put away by ⌘\ stays drawn as it slides from sight.
    func standing(_ shown: Bool, live: Bool, width: Double) -> some View {
        frame(width: width)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(live)
            .disabled(!live)
            .accessibilityHidden(!live)
    }
}

/// Where the main surface is drawn: its own place, its trailing corners rounded at a panel's corner and its leading ones too where
/// it meets the card's edge (`corner`), and the side panel's place beside it too (`reach`), where its body is drawn as it glides in from there (``HostedPanes``),
/// under the panel sliding with it.
private struct MainEdge: Shape {
    let corner: Double
    let reach: Double

    func path(in rect: CGRect) -> Path {
        Path(
            roundedRect: CGRect(x: rect.minX - reach, y: rect.minY, width: rect.width + reach, height: rect.height),
            cornerRadii: RectangleCornerRadii(topLeading: corner, bottomLeading: corner, bottomTrailing: Look.Corner.panel, topTrailing: Look.Corner.panel)
        )
    }
}

/// An AppKit view hosted in the SwiftUI shell as it is: SwiftUI gives it all the room it is offered, asking it no size, and it draws,
/// lays out and takes events itself.
struct Hosted: NSViewRepresentable {
    let view: NSView

    func makeNSView(context _: Context) -> NSView {
        view
    }

    func updateNSView(_: NSView, context _: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: NSView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// The side panel's trailing edge as its divider (DESIGN.md, "Dividers"): an invisible strip centred on the hairline that takes
/// the pointer with the left-right resize cursor; a drag resizes the panel from where it began, in whole points, between its least
/// and most, the width kept once it ends, and a click that moves nothing keeps nothing; a double-click puts its standard back;
/// VoiceOver nudges it.
struct SidePanelDivider: View {
    let shell: ShellModel
    @Environment(\.layoutDirection) private var direction
    @State private var began: Double?

    var body: some View {
        Color.clear
            .frame(width: DividerMeasure.hit)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: .trailing))
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { drag in
                        guard began != nil || drag.translation.width != 0 else { return }
                        let from = began ?? shell.sidePanelWidth
                        began = from
                        shell.dragSidePanel(from: from, by: Double(drag.translation.width), rightToLeft: direction == .rightToLeft)
                    }
                    .onEnded { _ in
                        if began != nil { shell.keepSidePanelWidth() }
                        began = nil
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { shell.resetSidePanel() })
            .offset(x: DividerMeasure.hit / 2)
            .accessibilityElement()
            .accessibilityLabel(ShellWords.sidePanelWidth)
            .accessibilityValue("\(Int(shell.sidePanelWidth))")
            .accessibilityAdjustableAction { step in shell.nudgeSidePanel(step == .increment ? 1 : -1) }
            .accessibilityIdentifier(ShellIDs.sidePanelDivider)
    }
}
