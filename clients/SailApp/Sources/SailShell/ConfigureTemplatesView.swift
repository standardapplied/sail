import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession
import SwiftUI

/// The accessibility identifiers the drive finds Templates by; its rows are the page's rows (``ShellIDs/configureRow(_:_:)``).
package enum TemplateIDs {
    package static let page = "template.page", refresh = "template.refresh", refusal = "template.refusal", notice = "template.notice", listRefresh = "templates.refresh", session = "template.session", standing = "template.standing"
    package static let name = "templates.name", slug = "templates.slug", description = "templates.description", addRepository = "templates.addRepository"
    package static let size = "templates.size"

    /// A button of a template's page, by what it offers.
    package static func offer(_ offer: TemplateOffer) -> String {
        "template.offer.\(offer)"
    }

    /// A row's refusal and its Dismiss, by the template's slug.
    package static func rowRefusal(_ slug: String) -> String {
        "templates.refusal.\(slug)"
    }

    package static func rowDismiss(_ slug: String) -> String {
        "templates.dismiss.\(slug)"
    }

    /// A repository's address, folder and remove button, and a field of the custom size.
    package static func url(_ row: Int) -> String {
        "templates.url.\(row)"
    }

    package static func path(_ row: Int) -> String {
        "templates.path.\(row)"
    }

    package static func remove(_ row: Int) -> String {
        "templates.remove.\(row)"
    }

    package static func custom(_ part: RepositoriesAndSize.Part) -> String {
        "templates.custom.\(part)"
    }
}

extension TemplateOffer {
    /// Its button's words.
    func words(buildsAgain: Bool) -> String {
        switch self {
        case .build: buildsAgain ? NamedTemplateWords.buildAgain : NamedTemplateWords.build
        case .edit: NamedTemplateWords.edit
        case .continueEditing: NamedTemplateWords.continueEditing
        case .save: NamedTemplateWords.saveVersion
        case .discard: NamedTemplateWords.discard
        case .takeOver: NamedTemplateWords.takeOver
        case .change: NamedTemplateWords.change
        case .makeDefault: NamedTemplateWords.makeDefault
        case .delete: NamedTemplateWords.delete
        }
    }
}

/// Templates: the company's named templates, one row each with the default marked in words, the person's channels that use it and
/// where it stands, its ⋯ offering Make default and Delete where they are the person's; a refusal of either under its row in the
/// server's words. Read first, a failure says why with Try again, none at all one notice.
struct TemplatesPageView: View {
    let pages: ConfigurePages
    let configure: ConfigureModel
    @State private var arrived = false
    @State private var keyed: String?

    private var templates: ConfigureTemplates {
        pages.templates
    }

    var body: some View {
        PageFrame(NamedTemplateWords.templates) {
            switch templates.list?.state {
            case .listed?, .empty?:
                Kit.Button(NamedTemplateWords.refresh, kind: .quiet, size: .small) { templates.refresh() }.accessibilityIdentifier(TemplateIDs.listRefresh)
            case .reading?, .failed?, nil:
                EmptyView()
            }
            if let adds = pages.adds(.templates) {
                Kit.Button(adds, size: .small) { configure.open(.new) }.accessibilityIdentifier(ShellIDs.configureAdd(.templates))
            }
        } content: {
            if let words = templates.list?.standingUnread { PageNote(words: words) }
            switch templates.list?.state {
            case .reading?, nil:
                Kit.Loader(Array(repeating: .page(glyph: true), count: 3), waitsOn: FoundationWords.waitingOn, said: NamedTemplateWords.reading, identifier: ShellIDs.configureLoader(.templates)) {
                    arrived = true
                }
                .onDisappear { DispatchQueue.main.async { arrived = false } }
            case let .failed(words, again)?:
                PageNotice(title: NamedTemplateWords.unread, words: words, failed: true, action: again ? FoundationWords.tryAgain : nil) { templates.list?.tryAgain() }
                    .transition(Kit.arrival(arrived))
            case .empty?:
                PageNotice(title: NamedTemplateWords.empty, words: NamedTemplateWords.emptySaid).transition(Kit.arrival(arrived))
            case let .listed(rows)?:
                listed(rows).transition(Kit.arrival(arrived))
            }
        }
    }

    private func listed(_ rows: [TemplatesListModel.Row]) -> some View {
        PageSection {
            ForEach(rows) { row in
                TemplateRowView(row: row, keyed: keyed == row.id, templates: templates) { configure.open(.row(row.id)) }
            }
        }
        .modifier(PageKeys(ids: rows.map(\.id), asked: configure.pageKeysAsked, open: { configure.open(.row($0)) }, leave: configure.giveListKeys, keyed: $keyed))
    }
}

private struct TemplateRowView: View {
    let row: TemplatesListModel.Row
    let keyed: Bool
    let templates: ConfigureTemplates
    let open: () -> Void

    var body: some View {
        let busy = row.busy.map(NamedTemplateWords.underWay)
        VStack(alignment: .leading, spacing: 0) {
            Kit.ListRow(
                row.name, detail: Self.detail(row), glyph: .icon(ConfigurePage.templates.icon), accessory: (busy ?? row.standing).map(Kit.RowAccessory.word) ?? .none,
                actions: actions, selected: keyed, main: true, press: open
            )
            .accessibilityIdentifier(ShellIDs.configureRow(.templates, row.id))
            if let refusal = row.refusal {
                TemplateRefusalNote(problem: refusal.problem, identifier: TemplateIDs.rowRefusal(row.id), dismissIdentifier: TemplateIDs.rowDismiss(row.id)) {
                    templates.list?.dismissRefusal(row.id)
                }
                // From the row's title column to its accessory's edge.
                .padding(.leading, ListRowMeasure.mainInset + ListRowMeasure.glyph + ListRowMeasure.glyphGap)
                .padding(.trailing, ListRowMeasure.mainInset)
            }
        }
    }

    /// "Default · Used by # app": what of it there is.
    static func detail(_ row: TemplatesListModel.Row) -> String? {
        let parts = [row.isDefault ? NamedTemplateWords.defaultTemplate : nil, row.usedBy].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var actions: [Kit.RowAction] {
        guard row.busy == nil, !row.offers.isEmpty else { return [] }
        let items = row.offers.map { offer in
            MenuItem.row(MenuChoice("\(offer)", offer.words(buildsAgain: false), destructive: offer == .delete))
        }
        return [.more(items, tip: NamedTemplateWords.actions) { choice in
            if choice == "\(TemplateOffer.makeDefault)" { templates.list?.makeDefault(row.id) }
            if choice == "\(TemplateOffer.delete)" { templates.askDelete(row.id, named: row.name) }
        }]
    }
}

/// One template over Templates: Templates › its name, whose head carries Refresh, Change, Make default and Delete where they are the
/// person's; what it is and who uses it; where it stands, who is editing and its build, with what may be done with its template
/// under them; its repositories and size. A refusal stands where its verb was pressed. While the person edits it, the terminal
/// stands in the page's place, the template's name its crumb back.
struct TemplatePageView: View {
    let pages: ConfigurePages
    let configure: ConfigureModel
    @Environment(\.look) private var look

    private var templates: ConfigureTemplates {
        pages.templates
    }

    var body: some View {
        if let model = templates.page, let visit = templates.visit {
            VStack(alignment: .leading, spacing: 0) {
                PageHead(
                    NamedTemplateWords.edit, crumb: configure.crumb,
                    parent: Kit.PlaceLine.Crumb(model.page.name ?? model.slug, identifier: ShellIDs.configureEdited) { templates.leaveVisit() }
                ) { EmptyView() }
                Hosted(view: visit.view).id(ObjectIdentifier(visit)).accessibilityIdentifier(TemplateIDs.session)
            }
            .background(Color(look.surface))
        } else {
            page(templates.page)
        }
    }

    private func page(_ model: TemplatePageModel?) -> some View {
        let page = model?.page
        return PageFrame(page?.name ?? NamedTemplateWords.template, detail: page?.isDefault == true ? NamedTemplateWords.defaultTemplate : "", crumb: configure.crumb) {
            if let model, model.page.state == .shown {
                Kit.Button(NamedTemplateWords.refresh, kind: .quiet, size: .small) { templates.refresh() }.accessibilityIdentifier(TemplateIDs.refresh)
                ForEach(Self.head(model.page.offers), id: \.self) { offer in button(offer, model) }
            }
        } content: {
            OpenedRead(
                state: page?.state, loader: ShellIDs.configureLoader(.templates), reading: NamedTemplateWords.readingTemplate, unread: NamedTemplateWords.unreadTemplate,
                gone: (NamedTemplateWords.gone, NamedTemplateWords.goneSaid), again: { model?.tryAgain() }
            ) {
                if let model { VStack(alignment: .leading, spacing: Look.Space.xxl) { shown(model) } }
            }
        }
        .openedPageKeys(configure)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(TemplateIDs.page)
    }

    /// The head's offers; the template's own verbs stand under where it stands.
    static func head(_ offers: [TemplateOffer]) -> [TemplateOffer] {
        [TemplateOffer.makeDefault, .change, .delete].filter(offers.contains)
    }

    static func verbs(_ offers: [TemplateOffer]) -> [TemplateOffer] {
        offers.filter { !head(offers).contains($0) }
    }

    private func button(_ offer: TemplateOffer, _ model: TemplatePageModel) -> some View {
        let busy = model.busy.flatMap { Self.asks($0) == offer ? NamedTemplateWords.underWay($0) : nil }
        return Kit.Button(busy ?? offer.words(buildsAgain: model.page.buildsAgain), kind: offer == .delete ? .destructive : .secondary, size: .small, busy: busy != nil) {
            if offer == .change { configure.open(.edit(model.slug)) } else { templates.perform(offer) }
        }
        .disabled(model.busy != nil && busy == nil)
        .allowsHitTesting(busy == nil)
        .accessibilityIdentifier(TemplateIDs.offer(offer))
    }

    /// The offer a write on its way was asked by.
    static func asks(_ act: TemplateAct) -> TemplateOffer? {
        switch act {
        case .create: nil
        case .change: .change
        case .makeDefault: .makeDefault
        case .delete: .delete
        case .ask(.build): .build
        case .ask(.edit): .edit
        case .ask(.save): .save
        case .ask(.discard): .discard
        case .ask(.takeOver): .takeOver
        }
    }

    @ViewBuilder private func shown(_ model: TemplatePageModel) -> some View {
        let page = model.page
        if let words = page.standingUnread { PageNote(words: words) }
        if let notice = templates.notice {
            Kit.Banner(title: notice.title, sentence: notice.line) {}.accessibilityIdentifier(TemplateIDs.notice)
        }
        if let refusal = model.refusal, Self.asks(refusal.act).map({ Self.head(page.offers).contains($0) }) == true { refused(refusal, model) }
        if page.description != nil || page.usedBy != nil {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                if let description = page.description { Text(description).font(.interface(.body)).foregroundStyle(Color(look.text)) }
                if let usedBy = page.usedBy { Text(usedBy).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        template(model)
        if !page.repositories.isEmpty {
            PageSection(NamedTemplateWords.repositories) {
                ForEach(Array(page.repositories.enumerated()), id: \.offset) { _, repository in
                    Kit.ListRow(repository.title, detail: repository.detail, glyph: .icon(.symbol(.folder)), main: true, press: nil)
                }
            }
        }
        if let size = page.size {
            PageSection(NamedTemplateWords.size, note: page.sizeNotes.isEmpty ? nil : page.sizeNotes.joined(separator: " ")) {
                Kit.ListRow(size.title, detail: size.detail, glyph: .icon(.symbol(.computer)), main: true, press: nil)
            }
        }
    }

    /// Where it stands, why its last verb failed, its build's groups and its version; under them what may be done with it.
    private func template(_ model: TemplatePageModel) -> some View {
        let page = model.page, verbs = Self.verbs(page.offers)
        return VStack(alignment: .leading, spacing: Look.Space.m) {
            if page.standing != nil || page.version != nil || !page.build.isEmpty {
                PageSection(NamedTemplateWords.template) {
                    if let standing = page.standing {
                        TemplateSaid(title: standing, lines: page.lines, identifier: TemplateIDs.standing)
                    }
                    ForEach(Array(page.build.enumerated()), id: \.offset) { _, group in
                        Kit.ListRow(group.name, accessory: .word(NamedTemplateWords.mark(group.mark)), main: true, press: nil)
                    }
                    if let version = page.version { TemplateSaid(title: version.title, lines: [version.detail, page.note].compactMap(\.self)) }
                }
            }
            if !page.failure.isEmpty { Kit.InlineError(page.failure[0], remedy: page.failure.dropFirst().joined(separator: " ").nilIfEmpty) }
            if !verbs.isEmpty {
                HStack(spacing: Look.Space.s) {
                    ForEach(verbs, id: \.self) { offer in button(offer, model) }
                }
            }
            if let note = page.refreshNote { Text(note).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)) }
            if let refusal = model.refusal, Self.asks(refusal.act).map({ Self.head(page.offers).contains($0) }) != true { refused(refusal, model) }
        }
    }

    private func refused(_ refusal: TemplateRefusal, _ model: TemplatePageModel) -> some View {
        TemplateRefusalNote(problem: refusal.problem, identifier: TemplateIDs.refusal, dismissIdentifier: TemplateIDs.refusal + ".dismiss", dismiss: model.dismissRefusal)
    }
}

/// Why something asked did not take, in the server's words the width it has, and Dismiss on a line of its own at the end, its
/// word level with the trailing edge.
private struct TemplateRefusalNote: View {
    let problem: FieldProblem
    let identifier: String
    let dismissIdentifier: String
    let dismiss: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Kit.InlineError(problem).accessibilityIdentifier(identifier)
            Kit.Button(AgentWords.dismiss, kind: .quiet, size: .row, action: dismiss)
                .accessibilityIdentifier(dismissIdentifier)
                .padding(.trailing, -(ButtonSize.row.padding + Look.hairline))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityElement(children: .contain)
    }
}

/// What a template's card says of it, every line whole: where it stands (who is editing, why it is out of date, what is under
/// way) and the version it is at.
private struct TemplateSaid: View {
    let title: String
    let lines: [String]
    var identifier: String?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.interface(.label)).foregroundStyle(Color(look.text))
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.interface(.small)).foregroundStyle(Color(look.textSecondary))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, ListRowMeasure.mainInset)
        .padding(.vertical, Look.Space.s)
        .frame(maxWidth: .infinity, minHeight: ListRowMeasure.mainOneLine, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([title] + lines).joined(separator: ", "))
        .accessibilityIdentifier(identifier ?? "")
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
