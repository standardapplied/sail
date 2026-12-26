import SailAPI
import SailControls
import SailLook
import SailPanels
import SwiftUI

/// Configure's side panel (DESIGN-SYSTEM.md section 6, Configure), the kit's: its title row with no action, and a one-line row a page
/// with its icon, the one chosen on the chosen fill; ↑ and ↓ walk them, each page shown as the keys reach it, and entering Configure
/// gives the list the keys.
struct ConfigurePanel: View {
    let panel: ConfigureModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Kit.PanelTitleRow(ConfigureWords.configure)
            Scrolls {
                VStack(spacing: 0) {
                    ForEach(panel.pages, id: \.self) { page in
                        Kit.ListRow(page.title, glyph: .icon(page.icon), selected: page == panel.chosen, press: { panel.choose(page) })
                            .accessibilityIdentifier(ShellIDs.configurePage(page))
                    }
                }
                .listKeys(panel.pages.map(\.rawValue), chosen: panel.chosen.rawValue, asked: panel.keysAsked, titles: panel.titles, leave: panel.onLeave) { id in
                    if let page = ConfigurePage(rawValue: id) { panel.choose(page) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(look.panel))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.configurePanel)
    }
}

/// Configure's main surface: the page chosen, each its own view over its own model, in the look the window is drawn in. What
/// ``ChannelsView`` hosts.
struct ConfigureSurface: View {
    let shell: ShellModel
    let configure: ConfigureModel
    let pages: ConfigurePages
    let mono: MonoFaces

    var body: some View {
        ConfigurePageView(page: configure.chosen, shell: shell, pages: pages)
            .environment(\.look, shell.look)
            .environment(\.mono, mono)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(ShellIDs.configureSurface)
    }
}

/// Page `page` of Configure.
package struct ConfigurePageView: View {
    let page: ConfigurePage
    let shell: ShellModel
    let pages: ConfigurePages

    package init(page: ConfigurePage, shell: ShellModel, pages: ConfigurePages) {
        self.page = page
        self.shell = shell
        self.pages = pages
    }

    package var body: some View {
        switch page {
        case .company:
            CompanyPageView(shell: shell, model: pages.company, people: pages.people)
        case .agents:
            ReadPage(page: page, read: pages.agents, empty: ConfigureWords.noAgents) { ConfigureRows.agents($0, channel: pages.channelName) }
        case .routines:
            ReadPage(page: page, read: pages.routines, empty: ConfigureWords.noRoutines) { ConfigureRows.routines($0, channel: pages.channelName) }
        case .skills:
            ReadPage(page: page, read: pages.skills, empty: ConfigureWords.noSkills, rows: ConfigureRows.skills)
        case .integrations:
            ReadPage(page: page, read: pages.integrations, empty: ConfigureWords.noIntegrations, rows: ConfigureRows.integrations)
        case .computers:
            ReadPage(page: page, read: pages.computers, empty: ConfigureWords.noComputers, rows: ConfigureRows.computers)
        case .environments:
            EnvironmentsPage(pages: pages)
        }
    }
}

/// A page that lists what the server reads for it: its one section, ``ReadSection``.
private struct ReadPage<Body: Decodable & Equatable & Sendable>: View {
    let page: ConfigurePage
    let read: ConfigureRead<Body>
    let empty: (title: String, words: String)
    let rows: (Body) -> [PageRowFacts]

    var body: some View {
        PageFrame(page.title) {
            ReadSection(page: page, title: page.title, read: read, empty: empty, rows: rows)
        }
    }
}

/// A section of page `page` that lists what the server reads for it: its rows under `title`, a skeleton of them while they are read, or
/// the page's notice that there are none or why they could not be read, with Try again where asking again may mend it; a later
/// read's failure said over the rows.
struct ReadSection<Body: Decodable & Equatable & Sendable>: View {
    let page: ConfigurePage
    let title: String
    let read: ConfigureRead<Body>
    let empty: (title: String, words: String)
    let rows: (Body) -> [PageRowFacts]
    /// The skeleton of this read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look

    var body: some View {
        switch read.shows {
        case .reading:
            PageSection(title) {
                Kit.Loader(Self.reading, waitsOn: PanelWords.waitingForServer, said: PanelWords.loading, identifier: ShellIDs.configureLoader(page)) { arrived = true }
                    .onDisappear { DispatchQueue.main.async { arrived = false } }
            }
        case let .failed(error):
            PageNotice(title: ConfigureWords.cannotRead(title), words: error.description, failed: true, action: Self.again(error), press: read.read)
                .transition(Kit.arrival(arrived))
        case let .read(body, failed):
            if let failed {
                Kit.Banner(.error, title: ConfigureWords.cannotRead(title), sentence: failed.description) {
                    if let again = Self.again(failed) { Kit.Button(again, size: .small, action: read.read) }
                }
                .accessibilityIdentifier(ShellIDs.configureNote(page))
            }
            let listed = rows(body)
            if listed.isEmpty {
                PageNotice(title: empty.title, words: empty.words).transition(Kit.arrival(arrived))
            } else {
                PageSection(title) {
                    PageList(listed) { ShellIDs.configureRow(page, $0) }.transition(Kit.arrival(arrived))
                }
            }
        }
    }

    /// A page's list being read: three of its rows under its title.
    static var reading: [SkeletonRow] {
        Array(repeating: .page(glyph: false), count: 3)
    }

    /// Try again, where asking again may mend what failed.
    private static func again(_ error: SailError) -> String? {
        error.mayTryAgain ? Said.tryAgain : nil
    }
}

/// Environments: the person's channels, each opening its own Environment in its channel, where it is set up and edited.
private struct EnvironmentsPage: View {
    let pages: ConfigurePages

    var body: some View {
        PageFrame(ConfigureWords.environments) {
            let rows = ConfigureRows.environments(pages.channels)
            if rows.isEmpty {
                PageNotice(title: ConfigureWords.noEnvironments.title, words: ConfigureWords.noEnvironments.words)
            } else {
                PageSection(ConfigureWords.environments, note: ConfigureWords.environmentsNote) {
                    PageList(rows, id: { ShellIDs.configureRow(.environments, $0) }, press: { pages.onEnvironment($0) })
                }
            }
        }
    }
}

/// The rows each list of Configure draws, from what the server answered: what each is, what it does and whether it is on.
package enum ConfigureRows {
    /// A routine: its name, its channel and what wakes it, Off where it is not on.
    package static func routines(_ body: Routines, channel: (String) -> String?) -> [PageRowFacts] {
        body.routines.map { routine in
            let wakes = switch routine.trigger {
            case .known(.schedule): ConfigureWords.onASchedule(routine.schedule, zone: routine.timezone)
            case .known(.webhook): ConfigureWords.byItsWebhook
            case .known(.manual): ConfigureWords.byHand
            case let .unknown(word): word
            }
            let detail = [channel(routine.channelID).map { "# \($0)" }, wakes].compactMap(\.self).joined(separator: ConfigureWords.between)
            return PageRowFacts(id: routine.id, title: routine.name, detail: detail, note: routine.enabled ? nil : ConfigureWords.off)
        }
    }

    /// A skill: its name, what it is for, and Every channel where each takes it.
    package static func skills(_ body: Skills) -> [PageRowFacts] {
        body.skills.map { skill in
            PageRowFacts(id: skill.id, title: skill.name, detail: skill.description, note: skill.autoAttach ? ConfigureWords.everyChannel : nil)
        }
    }

    /// An integration: its name, how an agent reaches it, Off where it is not on.
    package static func integrations(_ body: Integrations) -> [PageRowFacts] {
        body.integrations.map { integration in
            let reached = switch integration.kind {
            case .known(.mcpStdio): ConfigureWords.byACommand
            case .known(.mcpHTTP): ConfigureWords.overHTTP
            case let .unknown(word): word
            }
            return PageRowFacts(id: integration.id, title: integration.name, detail: reached, note: integration.enabled ? nil : ConfigureWords.off)
        }
    }

    /// A computer the work runs on: its name, Cloud or a person's Mac and how many of its computers run, Online or Offline.
    package static func computers(_ body: Runners) -> [PageRowFacts] {
        body.runners.map { runner in
            let kind = switch runner.kind {
            case .known(.cloud): ConfigureWords.cloud
            case .known(.mac): ConfigureWords.yourMac
            case let .unknown(word): word
            }
            let status = switch runner.status {
            case .known(.online): ConfigureWords.online
            case .known(.offline): ConfigureWords.offline
            // Draining (W3) is said as the server's word, as the Mac said it while the kit did not know it.
            case .known(.draining): CompanyRunner.Status.draining.rawValue
            case let .unknown(word): word
            }
            let detail = kind + ConfigureWords.between + ConfigureWords.running(runner.activeComputers, of: runner.maxComputers)
            return PageRowFacts(id: runner.id, title: runner.name, detail: detail, note: status)
        }
    }

    /// An agent the company offers: its name, its harness and the channels that offer it by name, Asks first where it asks before it
    /// acts.
    package static func agents(_ body: CompanyAgents, channel: (String) -> String?) -> [PageRowFacts] {
        body.agents.map { agent in
            let channels = agent.channels.compactMap(channel).map { "# \($0)" }.joined(separator: ", ")
            let detail = ([agent.harness] + (channels.isEmpty ? [] : [channels])).joined(separator: ConfigureWords.between)
            return PageRowFacts(id: agent.id, title: agent.name, detail: detail, note: agent.asksFirst ? ConfigureWords.asksFirst : nil)
        }
    }

    /// A person of the company: their name, their handle, and their role as one capitalised word (``ConfigureWords/role(_:)``),
    /// one the app does not know of too.
    package static func people(_ body: People) -> [PageRowFacts] {
        body.people.map { person in
            let role = switch person.role {
            case let .known(role): role.rawValue
            case let .unknown(word): word
            }
            return PageRowFacts(id: person.id, title: person.name, detail: person.handle, note: ConfigureWords.role(role))
        }
    }

    /// A channel's Environment, by its channel.
    package static func environments(_ channels: [Channel]) -> [PageRowFacts] {
        channels.map { PageRowFacts(id: $0.id, title: "# \($0.name)", detail: ChannelPart.environment.said) }
    }
}

extension ConfigureWords {
    static let off = "Off", everyChannel = "Every channel", byItsWebhook = "When its webhook is called", byHand = "When run by hand"
    static let byACommand = "MCP, a command its computer runs", overHTTP = "MCP, over HTTP", cloud = "Cloud", yourMac = "Your Mac"
    static let online = "Online", offline = "Offline", between = " · "
    static let environmentsNote = "Each channel's computer is set up in its Environment."
    static let noRoutines = (title: "No routines yet", words: "Routines wake on a schedule, a webhook or by hand, and start threads in their channel.")
    static let noSkills = (title: "No skills yet", words: "Skills an admin adds are offered to the company's agents.")
    static let noIntegrations = (title: "No integrations yet", words: "Integrations an admin adds connect the company's agents to other tools.")
    static let noComputers = (title: "No computers yet", words: "Cloud computers and your Macs that run the work show here.")
    static let noEnvironments = (title: "No channels yet", words: "Each channel has its own Environment. Create a channel in Home first.")

    static func onASchedule(_ schedule: String?, zone: String?) -> String {
        ["On a schedule", schedule, zone].compactMap(\.self).joined(separator: ", ")
    }

    static func running(_ active: Int, of most: Int) -> String {
        "\(active) of \(most) computers running"
    }

    static let people = "People", asksFirst = "Asks first"

    /// A role as a person's row says it, whatever the server calls it: one word, capitalised ("admin", "VIEWER": Admin, Viewer).
    static func role(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst().lowercased()
    }
    static let noAgents = (title: "No agents yet", words: "The agents a channel's Environment offers show here, with the channels that offer them.")
    static let noPeople = (title: "No one here yet", words: "Everyone signed in to this company shows here.")

    static func cannotRead(_ what: String) -> String {
        "\(what) could not be read"
    }
}
