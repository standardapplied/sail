import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// The accessibility identifiers the drive finds a channel's setup by.
package enum ChannelSetupIDs {
    package static let page = "channel.setup", loader = "channel.setup.loader", environment = "channel.setup.environment"
    /// Why what the person may do could not be read.
    package static let standing = "channel.setup.standing"

    /// A section, by its page of Settings; the template's is ``template``.
    package static func section(_ page: ConfigurePage) -> String {
        "channel.setup.\(page.rawValue)"
    }

    package static let template = "channel.setup.template"

    /// What a section offers at its foot, and why the last write asked there did not take.
    package static func offer(_ section: String) -> String {
        section + ".offer"
    }

    package static func refusal(_ section: String) -> String {
        section + ".refusal"
    }

    /// An agent's, a skill's or a connector's row, by its id, and a skill's Detach.
    package static func row(_ id: String) -> String {
        "channel.setup.row.\(id)"
    }

    package static func detach(_ id: String) -> String {
        "channel.setup.detach.\(id)"
    }
}

/// A channel's setup under the channel's header (``ChannelSetupModel``), drawn as a page of Settings is: Template, with what it gives
/// the channel's sandboxes, Change template and Open Environment; Agents, Skills and Connectors, a row each opening its own page in
/// Settings, with what the person may add under them. A section with nothing in it is its offer alone, or is not drawn. One write at
/// a time: what asked it says so in place and every other is off; one refused is said under its section until it is let go. ↑ and ↓
/// walk the rows, Return opens one, Escape gives the keys back to the channels' list.
struct ChannelSetupView: View {
    let model: ChannelSetupModel
    let place: ChannelSetupPlace
    @State private var keyed: String?

    var body: some View {
        let page = model.page
        PageColumn {
            OpenedRead(
                state: page.state, loader: ChannelSetupIDs.loader, reading: ChannelSetupWords.reading, unread: ChannelSetupWords.unread,
                gone: (ChannelSetupWords.gone, ChannelSetupWords.goneSaid), again: model.tryAgain
            ) {
                VStack(alignment: .leading, spacing: Look.Space.xxl) {
                    if let words = page.standingUnread { PageNote(words: words).accessibilityIdentifier(ChannelSetupIDs.standing) }
                    if page.isEmpty {
                        PageNotice(title: ChannelSetupWords.empty, action: ChannelSetupWords.openEnvironment) { model.onEnvironment(model.channel) }
                    } else {
                        sections(page)
                    }
                }
            }
        }
        .modifier(RestingKeys(asked: place.keysAsked, takes: place.takeAsked, ids: Self.opened(page), keyed: $keyed, open: open) {
            place.onLeave()
            return true
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ChannelSetupIDs.page)
    }

    @ViewBuilder private func sections(_ page: ChannelSetupPage) -> some View {
        ForEach(page.unread, id: \.self) { words in
            PageNote(words: words) { refresh() }
        }
        SetupTemplate(model: model, refresh: refresh)
        if page.agents != .absent {
            SetupSection(ChannelSetupWords.agents, id: ChannelSetupIDs.section(.agents), count: page.agents.content?.count) {
                rows(page.agents, icon: .agent, open: model.onAgent)
            } foot: {
                if let offer = page.agents.offer { SetupOffer(offer, id: ChannelSetupIDs.section(.agents)) { model.onNewAgent(model.channel) } }
            }
        }
        if page.skills != .absent {
            SetupSection(ChannelSetupWords.skills, id: ChannelSetupIDs.section(.skills), count: page.skills.content?.count) {
                rows(page.skills, icon: .skill, open: model.onSkill)
            } foot: {
                if let offer = page.skills.offer {
                    SetupPicker(offer: offer, busy: attaching, off: model.busy != nil, choices: page.skillChoices, id: ChannelSetupIDs.section(.skills), opened: refresh, choose: model.attach(skill:))
                }
                SetupRefusal(model: model, of: ChannelSetupIDs.section(.skills)) { !$0.isTemplate }
            }
        }
        if page.connectors != .absent {
            SetupSection(ChannelSetupWords.connectors, id: ChannelSetupIDs.section(.connectors), count: page.connectors.content?.count) {
                rows(page.connectors, icon: .connector, open: model.onConnector)
            } foot: {
                if let offer = page.connectors.offer { SetupOffer(offer, id: ChannelSetupIDs.section(.connectors)) { model.onNewConnector(model.channel) } }
            }
        }
    }

    private func rows(_ section: ChannelSetupPage.Section<[ChannelSetupPage.Row]>, icon: Symbol, open: @escaping @MainActor (String) -> Void) -> some View {
        ForEach(section.content ?? []) { row in
            SetupRow(row: row, icon: icon, keyed: keyed == row.id, busy: model.busy, detach: model.detach(skill:)) { open(row.id) }
        }
    }

    /// What Attach a skill says while the channel is attached one.
    private var attaching: String? {
        if case .attach? = model.busy { model.busy.map(ChannelSetupWords.underWay) } else { nil }
    }

    private func refresh() {
        Task { await model.refresh() }
    }

    /// The rows the keys walk, in the page's order.
    static func opened(_ page: ChannelSetupPage) -> [String] {
        [page.agents, page.skills, page.connectors].flatMap { $0.content ?? [] }.map(\.id)
    }

    /// Return on the row the keys stand on: its own page in Settings.
    private func open(_ id: String) {
        let page = model.page, holds = { (section: ChannelSetupPage.Section<[ChannelSetupPage.Row]>) in section.content?.contains { $0.id == id } == true }
        if holds(page.agents) { model.onAgent(id) } else if holds(page.skills) { model.onSkill(id) } else if holds(page.connectors) { model.onConnector(id) }
    }
}

extension ChannelSetupAsk {
    var isTemplate: Bool {
        if case .assign = self { true } else { false }
    }
}

/// A section of the page: its rows in the page's box under its name, or its name alone, over what it offers.
private struct SetupSection<Rows: View, Foot: View>: View {
    let title: String
    let id: String
    let count: Int?
    let note: String?
    let rows: Rows?
    let foot: Foot

    /// `count`: how many rows it holds; nil, none, and no box is drawn.
    init(_ title: String, id: String, count: Int?, @ViewBuilder rows: () -> Rows, @ViewBuilder foot: () -> Foot) {
        self.init(title, id: id, count: count, note: nil, rows: count.map { _ in rows() }, foot: foot())
    }

    init(_ title: String, id: String, count: Int? = nil, note: String?, rows: Rows?, foot: Foot) {
        self.title = title
        self.id = id
        self.count = count
        self.note = note
        self.rows = rows
        self.foot = foot
    }

    var body: some View {
        VStack(alignment: .leading, spacing: rows == nil ? Look.Space.s : Look.Space.m) {
            if let rows { PageSection(title, count: count, note: note) { rows } } else { Eyebrow(title) }
            foot
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }
}

/// The channel's template: its name and where it stands, then the repositories it clones and the size it gives a sandbox, a row each;
/// under them Change template, whose choices are the kit's menu with the channel's own checked, and Open Environment, always there,
/// as the Environment is where a channel with no template is set up.
private struct SetupTemplate: View {
    let model: ChannelSetupModel
    let refresh: () -> Void

    var body: some View {
        let section = model.page.template, content = section.content
        SetupSection(
            ChannelSetupWords.template, id: ChannelSetupIDs.template, note: content.flatMap { $0.sizeNotes.isEmpty ? nil : $0.sizeNotes.joined(separator: " ") },
            rows: content.map(TemplateRows.init), foot: foot(offer: section.offer)
        )
    }

    @ViewBuilder private func foot(offer: String?) -> some View {
        HStack(spacing: Look.Space.s) {
            if let offer {
                SetupPicker(
                    offer: offer, busy: model.busy.flatMap { $0.isTemplate ? ChannelSetupWords.underWay($0) : nil }, off: model.busy != nil, choices: model.page.templateChoices,
                    id: ChannelSetupIDs.template, opened: refresh, choose: model.assign(template:)
                )
            }
            Kit.Button(ChannelSetupWords.openEnvironment, size: .small) { model.onEnvironment(model.channel) }.accessibilityIdentifier(ChannelSetupIDs.environment)
        }
        SetupRefusal(model: model, of: ChannelSetupIDs.template, which: \.isTemplate)
    }
}

/// What the channel's template is and gives its sandboxes, which nothing opens.
private struct TemplateRows: View {
    let template: ChannelSetupPage.Template

    var body: some View {
        let state = template.name == nil ? Kit.RowAccessory.none : .word(template.state)
        Kit.ListRow(template.name ?? template.state, detail: template.stateSaid, glyph: .icon(.symbol(.environment)), accessory: state, main: true, press: nil)
        ForEach(Array(template.repositories.enumerated()), id: \.offset) { _, repository in
            Kit.ListRow(repository.title, detail: repository.detail, glyph: .icon(.symbol(.folder)), main: true, press: nil)
        }
        if let size = template.size { Kit.ListRow(size.title, detail: size.detail, glyph: .icon(.symbol(.computer)), main: true, press: nil) }
    }
}

/// An agent's, a skill's or a connector's row, pressed to open its own page: its name over what it says of itself, and at its end
/// where it stands, in words (Needs you in flare), or Detach where the person may take it off the channel.
private struct SetupRow: View {
    let row: ChannelSetupPage.Row
    let icon: Symbol
    let keyed: Bool
    let busy: ChannelSetupAsk?
    let detach: @MainActor (String) -> Void
    let open: () -> Void

    var body: some View {
        Kit.ListRow(
            row.title, detail: row.lines.first, more: Array(row.lines.dropFirst()), glyph: .icon(.symbol(icon)), accessory: accessory, button: button, selected: keyed,
            emphasised: row.needsYou, main: true, press: open
        )
        .accessibilityLabel(row.said)
        .accessibilityIdentifier(ChannelSetupIDs.row(row.id))
    }

    private var accessory: Kit.RowAccessory {
        guard let state = row.state else { return .none }
        return row.needsYou ? .needsYou(state) : .word(state)
    }

    private var button: Kit.RowButton? {
        guard row.detaches else { return nil }
        let going = busy == .detach(row.id)
        return Kit.RowButton(going ? ChannelSetupWords.underWay(.detach(row.id)) : ChannelSetupWords.detach, busy: going, off: busy != nil, identifier: ChannelSetupIDs.detach(row.id)) {
            detach(row.id)
        }
    }
}

/// What a section offers that opens elsewhere: New agent, Add a connector.
private struct SetupOffer: View {
    let words: String
    let section: String
    let press: () -> Void

    init(_ words: String, id section: String, press: @escaping () -> Void) {
        self.words = words
        self.section = section
        self.press = press
    }

    var body: some View {
        Kit.Button(words, size: .small, action: press).accessibilityIdentifier(ChannelSetupIDs.offer(section))
    }
}

/// What a section offers one of `choices` for, in the kit's menu under it, read again as it opens; `busy`: what it says while its
/// write is on its way; `off` while any is.
private struct SetupPicker: View {
    let offer: String
    let busy: String?
    let off: Bool
    let choices: [ChannelSetupPage.Choice]
    let id: String
    let opened: () -> Void
    let choose: @MainActor (String) -> Void
    @State private var open = false

    var body: some View {
        Kit.Button(busy ?? offer, size: .small, chevron: busy == nil, busy: busy != nil) {
            open = true
            opened()
        }
        .kitMenu(isPresented: $open, from: .popUp, items: choices.map { .row(MenuChoice($0.id, $0.title, checked: $0.chosen)) }) { choose($0) }
        .disabled(off && busy == nil)
        .allowsHitTesting(busy == nil)
        .accessibilityIdentifier(ChannelSetupIDs.offer(id))
    }
}

/// Why the last write asked in a section did not take, in the server's words with what to do, until it is dismissed.
private struct SetupRefusal: View {
    let model: ChannelSetupModel
    let section: String
    let which: (ChannelSetupAsk) -> Bool

    init(model: ChannelSetupModel, of section: String, which: @escaping (ChannelSetupAsk) -> Bool) {
        self.model = model
        self.section = section
        self.which = which
    }

    var body: some View {
        if let refusal = model.refusal, which(refusal.ask) {
            HStack(spacing: Look.Space.s) {
                Kit.InlineError(refusal.problem)
                Spacer(minLength: 0)
                Kit.Button(AgentWords.dismiss, kind: .quiet, size: .small, action: model.dismissRefusal)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(ChannelSetupIDs.refusal(section))
        }
    }
}
