import SailAPI
import SailDesign
import SailPanels
import SailPhoneAgents
import SailPhoneSession
import SailPhoneShell
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The company's templates, from Configure (``TemplatesListModel``): each with its name, that it is the default, the person's channels
/// that use it and where it stands, in words; a row opening the template's page; Make default and Delete by a swipe or the row's menu,
/// Delete asked first; the bar's plus for a new one. A refusal is said under its row in the server's words. A pull reads them again.
struct TemplatesScreen: View {
    let session: PhoneSession
    let pages: TemplatePages
    let launch: TemplatesLaunch
    /// Taken as the page appears, so a view made and never shown holds nothing.
    @State private var held: TemplatesListHold?
    @Environment(\.look) private var look

    init(session: PhoneSession, pages: TemplatePages, launch: TemplatesLaunch = TemplatesLaunch()) {
        self.session = session
        self.pages = pages
        self.launch = launch
    }

    var body: some View {
        ZStack {
            Color(look.ground).ignoresSafeArea()
            if let held { TemplatesPage(held: held, standing: pages.standing, launch: launch) }
        }
        .onAppear { if held?.hold.closed != false { held = pages.list(for: session) } }
    }
}

private struct TemplatesPage: View {
    let held: TemplatesListHold
    let standing: @MainActor () -> AgentsStanding
    let launch: TemplatesLaunch
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.scenePhase) private var scene

    private var model: TemplatesListModel {
        held.model
    }

    var body: some View {
        @Bindable var held = held
        return List {
            Group { content }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color(look.ground))
                .listRowSeparator(.hidden)
        }
        .pickList(on: look.ground)
        .environment(\.defaultMinListRowHeight, 0)
        .configureLoader(reading: model.state == .reading, rows: 4, said: NamedTemplateWords.reading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(NamedTemplateWords.templates)
        .toolbar {
            if model.mayCreate {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: begin) { LineIconView(icon: .plus, size: TouchIcon.barLine) }
                        .tip(NamedTemplateWords.newTemplate)
                        .accessibilityLabel(NamedTemplateWords.newTemplate)
                        .accessibilityIdentifier("templates-new")
                }
            }
        }
        .refreshable { await model.refresh() }
        .feels(ConfigureWrite(underWay: rows.contains { $0.busy != nil }, refused: rows.contains { $0.refusal != nil }))
        .alert(
            held.deleting.map { NamedTemplateWords.deleteAsk($0.name) } ?? "",
            isPresented: Binding(get: { held.deleting != nil }, set: { if !$0 { held.deleting = nil } }), presenting: held.deleting
        ) { row in
            Button(NamedTemplateWords.delete, role: .destructive) { held.delete(row.id) }
            Button(FormWords.cancel, role: .cancel) {}
        } message: { _ in
            Text(NamedTemplateWords.deleteSaid)
        }
        .onAppear { held.appear(in: shell) }
        .onChange(of: scene) { _, scene in if scene == .active { Task { await model.refresh() } } }
        .onChange(of: standing()) { _, _ in model.heard() }
        .onChange(of: rows.map(\.id), initial: true) { _, ids in launchOnce(ids) }
        .accessibilityIdentifier("templates-page")
    }

    private var rows: [TemplatesListModel.Row] {
        if case let .listed(rows) = model.state { rows } else { [] }
    }

    @ViewBuilder private var content: some View {
        if let words = model.standingUnread, model.state != .reading { ConfigureQuiet(words: words) }
        // Of a template that has no row: one whose create was refused after its form had gone.
        ForEach(held.unsaid.bySlug.values.filter { refused in !rows.contains { $0.id == refused.slug } }.sorted { $0.slug < $1.slug }, id: \.slug) { refused in
            notice(NamedTemplateWords.notDone(refused.name, refused.problem.said), refused.problem.remedy, slug: refused.slug)
        }
        switch model.state {
        case .reading: EmptyView()
        case let .failed(words, again):
            ConfigureLack(title: NamedTemplateWords.unread, words: words, retry: again ? { model.tryAgain() } : nil)
        case .empty:
            ConfigureLack(
                title: NamedTemplateWords.empty, words: NamedTemplateWords.emptySaid,
                offer: model.mayCreate ? .init(words: NamedTemplateWords.newTemplate, id: "templates-empty-new", press: begin) : nil
            )
        case let .listed(rows):
            ForEach(rows) { row in
                TemplateRow(
                    row: row, open: { shell?.push(.configure(.template(row.id))) }, makeDefault: { held.makeDefault(row.id) }, delete: { held.deleting = row }
                )
                if let problem = held.problem(of: row) { notice(problem.said, problem.remedy, slug: row.id) }
            }
        }
        Color.clear.frame(height: Look.Space.xxl).accessibilityHidden(true)
    }

    private func notice(_ said: String, _ remedy: String?, slug: String) -> some View {
        TouchNotice(said, tone: .refused, remedy: remedy, close: { held.dismiss(slug) })
            .padding(.horizontal, TouchCard.side)
            .padding(.vertical, Look.Space.xs)
            .accessibilityIdentifier("templates-refused-" + slug)
    }

    /// The form, its own where one is held already.
    private func begin() {
        if model.form == nil { model.beginCreating() }
        shell?.push(.configure(.newTemplate))
    }

    private func launchOnce(_ ids: [String]) {
        guard !held.hold.launched, let slug = launch.deletes, ids.contains(slug) else { return }
        held.hold.launched = true
        held.delete(slug)
    }
}

/// A template's row: its name, that it is the default and who uses it each on a line, and where it stands (or the write on its way) at
/// its end.
private struct TemplateRow: View {
    let row: TemplatesListModel.Row
    let open: () -> Void
    let makeDefault: () -> Void
    let delete: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        ConfigureRow(
            title: row.name, lines: TemplateRowWords(row).lines, note: TemplateRowWords(row).note, opens: true, open: open
        ) { ConfigureSymbol(symbol: .environment) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if row.busy == nil {
                    if row.offers.contains(.delete) { deleteButton.tint(Color(look.error)) }
                    if row.offers.contains(.makeDefault) { defaultButton.tint(Color(look.textSecondary)) }
                }
            }
            .contextMenu {
                if row.busy == nil {
                    if row.offers.contains(.makeDefault) { defaultButton }
                    if row.offers.contains(.delete) { deleteButton }
                }
            }
            .accessibilityIdentifier("templates-row-" + row.id)
    }

    private var defaultButton: some View {
        Button(NamedTemplateWords.makeDefault, action: makeDefault)
    }

    private var deleteButton: some View {
        Button(NamedTemplateWords.delete, role: .destructive, action: delete)
    }
}

/// Where a template row's words stand.
struct TemplateRowWords: Equatable {
    let lines: [String]
    let note: String?

    init(_ row: TemplatesListModel.Row) {
        lines = [row.isDefault ? NamedTemplateWords.defaultTemplate : nil, row.usedBy].compactMap(\.self)
        note = row.busy.map(NamedTemplateWords.underWay) ?? row.standing
    }
}
