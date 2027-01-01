import SailAPI
import SailDesign
import SailPanels
import SailPhoneAgents
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// One template's page (``TemplatePageModel``), pushed from its row: its name in the bar; its description and who uses it; where it
/// stands and who edits it, in words, with the groups of a build; what may be done with its build and its edit; its repositories,
/// size and version; and at the foot Change, Make default and Delete. Each offer is a plain button, busy in place while its write is on
/// its way, and a refusal is said under the buttons that asked, in the server's words. It is read again as it shows, as the app comes
/// back and by a pull. Deleted from here it goes back; deleted elsewhere it says so.
struct TemplateScreen: View {
    let session: PhoneSession
    let slug: String
    let pages: TemplatePages
    let launch: TemplatesLaunch
    /// Taken as the page appears, so a view made and never shown holds nothing.
    @State private var held: TemplatePageHold?
    @Environment(\.look) private var look

    init(session: PhoneSession, slug: String, pages: TemplatePages, launch: TemplatesLaunch = TemplatesLaunch()) {
        self.session = session
        self.slug = slug
        self.pages = pages
        self.launch = launch
    }

    var body: some View {
        ZStack {
            Color(look.ground).ignoresSafeArea()
            if let held { TemplateDetail(held: held, standing: pages.standing, launch: launch) }
        }
        .onAppear { if held?.hold.closed != false { held = pages.page(slug, for: session) } }
    }
}

private struct TemplateDetail: View {
    let held: TemplatePageHold
    let standing: @MainActor () -> AgentsStanding
    let launch: TemplatesLaunch
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.scenePhase) private var scene

    private static let end = "end"

    private var model: TemplatePageModel {
        held.model
    }

    private var slug: String {
        model.slug
    }

    var body: some View {
        @Bindable var held = held
        let page = model.page
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    content(page)
                    Color.clear.frame(height: Look.Space.xxl).accessibilityHidden(true).id(Self.end)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .configureLoader(reading: page.state == .reading, rows: 4, said: NamedTemplateWords.readingTemplate)
            }
            .onChange(of: page.state, initial: true) { _, state in
                guard state != .reading else { return }
                if launch.scrolled { Task { reader.scrollTo(Self.end, anchor: .bottom) } }
                if state == .shown { launchOnce() }
            }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(page.name ?? NamedTemplateWords.template, detail: page.isDefault ? NamedTemplateWords.defaultTemplate : nil)
        .refreshable { await model.refresh() }
        .feels(ConfigureWrite(underWay: model.busy != nil, refused: model.refusal != nil || held.terminalRefusal != nil))
        .sheet(isPresented: $held.asksNote, onDismiss: held.noteDismissed) { TemplateNoteSheet(held: held) }
        .alert(NamedTemplateWords.discardAsk, isPresented: $held.asksDiscard) {
            Button(NamedTemplateWords.discard, role: .destructive) { model.discard() }
            Button(FormWords.cancel, role: .cancel) {}
        } message: {
            Text(NamedTemplateWords.discardSaid)
        }
        .alert(
            NamedTemplateWords.takeOverAsk,
            isPresented: Binding(get: { held.takingOver != nil }, set: { if !$0 { held.takingOver = nil } }), presenting: held.takingOver
        ) { ask in
            Button(NamedTemplateWords.takeOver) { held.takeOver(ask) }
            Button(FormWords.cancel, role: .cancel) {}
        } message: { ask in
            Text(ask.said)
        }
        .alert(NamedTemplateWords.deleteAsk(page.name ?? slug), isPresented: $held.asksDelete) {
            Button(NamedTemplateWords.delete, role: .destructive) { held.delete() }
            Button(FormWords.cancel, role: .cancel) {}
        } message: {
            Text(NamedTemplateWords.deleteSaid)
        }
        .onAppear {
            held.hold.appear(in: shell)
            model.heard()
            held.settle()
            Task { await model.refresh() }
        }
        .onChange(of: scene) { _, scene in if scene == .active { Task { await model.refresh() } } }
        .onChange(of: standing()) { _, _ in model.heard() }
        .onChange(of: page) { _, _ in held.settle() }
        .accessibilityIdentifier("template-page")
    }

    @ViewBuilder private func content(_ page: TemplatePage) -> some View {
        if let refused = held.unsaid.bySlug[slug] {
            notice(refused.problem.said, refused.problem.remedy, id: "template-unsaid") { held.unsaid.letGo(slug) }
        }
        switch page.state {
        case .reading: EmptyView()
        case let .failed(words, again):
            ConfigureLack(title: NamedTemplateWords.unreadTemplate, words: words, retry: again ? { model.tryAgain() } : nil)
        case .gone: ConfigureLack(title: NamedTemplateWords.gone, words: NamedTemplateWords.goneSaid)
        case .shown: shown(page)
        }
    }

    @ViewBuilder private func shown(_ page: TemplatePage) -> some View {
        if let words = page.standingUnread { ConfigureQuiet(words: words) }
        ForEach([page.description, page.usedBy].compactMap(\.self), id: \.self) { words in
            Text(words)
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, ConfigureMeasure.inset)
                .padding(.vertical, Look.Space.xs)
        }
        if let standing = page.standing { TemplateStanding(glyph: page.glyph, title: standing, lines: page.lines, build: page.build) }
        if !page.failure.isEmpty { TouchCardLines(page.failure).padding(.horizontal, TouchCard.side).accessibilityIdentifier("template-failure") }
        if let note = page.refreshNote {
            ConfigureQuiet(words: note)
            buttons { RowButton(NamedTemplateWords.refresh) { Task { await model.refresh() } }.accessibilityIdentifier("template-refresh") }
        }
        let lifecycle = page.offers.filter(TemplateOffers.isLifecycle)
        if !lifecycle.isEmpty {
            buttons { ForEach(lifecycle, id: \.self) { button($0, page: page) } }
        }
        refused { act in if case .ask = act { true } else { false } }
        if let why = held.terminalRefusal {
            notice(why, nil, id: "template-terminal-refused") { held.terminalRefusal = nil }
        }
        facts(page)
        let rest = page.offers.filter { !TemplateOffers.isLifecycle($0) }
        if !rest.isEmpty {
            buttons { ForEach(rest, id: \.self) { button($0, page: page) } }.padding(.top, Look.Space.l)
        }
        refused { act in if case .ask = act { false } else { true } }
    }

    @ViewBuilder private func facts(_ page: TemplatePage) -> some View {
        if !page.repositories.isEmpty {
            AgentsHead(title: EnvironmentWords.repositories, count: page.repositories.count)
            ForEach(Array(page.repositories.enumerated()), id: \.offset) { _, row in
                ConfigureRow(title: row.title, detail: row.detail, opens: false) { ConfigureSymbol(symbol: .folder) }
            }
        }
        if let size = page.size {
            AgentsHead(title: NamedTemplateWords.size, count: nil)
            ConfigureRow(title: size.title, detail: size.detail, opens: false) { ConfigureSymbol(symbol: .computer) }
            ForEach(page.sizeNotes, id: \.self) { ConfigureQuiet(words: $0) }
        }
        if let version = page.version {
            AgentsHead(title: EnvironmentWords.version, count: nil)
            ConfigureRow(title: version.title, detail: version.detail, opens: false) { ConfigureSymbol(symbol: .environment) }
            if let note = page.note {
                Text(note)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, ConfigureMeasure.inset + ConfigureMeasure.tile + ConfigureMeasure.gap)
                    .padding(.trailing, ConfigureMeasure.inset)
                    .accessibilityLabel(EnvironmentWords.note + ", " + note)
            }
        }
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        FlowLayout { content() }
            .padding(.horizontal, ConfigureMeasure.inset)
            .padding(.top, Look.Space.s)
    }

    /// An offer's button: busy, its spinner stands in its words' place, so no button changes width or moves another.
    private func button(_ offer: TemplateOffer, page: TemplatePage) -> some View {
        let said = TemplateOffers.words(offer, buildsAgain: page.buildsAgain)
        let busy = offer == .continueEditing ? held.opening : model.busy.map { TemplateOffers.asks(offer, $0) } == true
        let saying = offer == .continueEditing ? NamedTemplateWords.opening : model.busy.map(NamedTemplateWords.underWay)
        return Button { press(offer) } label: { Text(said).lineLimit(1).fixedSize().busy(busy, tinted: true) }
            .buttonStyle(RowButtonStyle(look: look))
            .disabled(model.busy != nil || held.opening)
            .accessibilityLabel(busy ? saying ?? said : said)
            .accessibilityIdentifier("template-" + "\(offer)")
    }

    private func press(_ offer: TemplateOffer) {
        held.pressed()
        switch offer {
        case .build: model.build()
        case .edit: model.edit()
        case .continueEditing: held.openTerminal()
        case .save:
            model.dismissRefusal()
            held.asksNote = true
        case .discard: held.asksDiscard = true
        case .takeOver: held.askTakeOver()
        case .change:
            if model.form == nil { model.beginChanging() }
            if model.form != nil { shell?.push(.configure(.templateChange(slug))) }
        case .makeDefault: model.makeDefault()
        case .delete: held.asksDelete = true
        }
    }

    @ViewBuilder private func refused(_ asked: (TemplateAct) -> Bool) -> some View {
        if let refusal = model.refusal, asked(refusal.act), !held.asksNote {
            notice(refusal.problem.said, refusal.problem.remedy, id: "template-refused") { model.dismissRefusal() }
        }
    }

    private func notice(_ said: String, _ remedy: String?, id: String, close: @escaping () -> Void) -> some View {
        TouchNotice(said, tone: .refused, remedy: remedy, close: close)
            .padding(.horizontal, TouchCard.side)
            .padding(.vertical, Look.Space.xs)
            .accessibilityIdentifier(id)
    }

    private func launchOnce() {
        guard !held.hold.launched, let presses = launch.presses else { return }
        held.hold.launched = true
        switch presses {
        case "build": press(.build)
        case "build-leave":
            press(.build)
            shell?.pop(.configure(.template(slug)))
        case "edit": press(.edit)
        case "continue": press(.continueEditing)
        case "save": press(.save)
        case "discard": press(.discard)
        case "delete": press(.delete)
        case "takeover": press(.takeOver)
        default: break
        }
    }
}

/// How the page's offers are said and grouped.
enum TemplateOffers {
    static func words(_ offer: TemplateOffer, buildsAgain: Bool) -> String {
        switch offer {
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

    /// It acts on the template's build or its edit, where every other acts on the template.
    static func isLifecycle(_ offer: TemplateOffer) -> Bool {
        switch offer {
        case .build, .edit, .continueEditing, .save, .discard, .takeOver: true
        case .change, .makeDefault, .delete: false
        }
    }

    /// Whether `act`, on its way, is what `offer` asked.
    static func asks(_ offer: TemplateOffer, _ act: TemplateAct) -> Bool {
        switch (offer, act) {
        case (.build, .ask(.build)), (.edit, .ask(.edit)), (.save, .ask(.save)), (.discard, .ask(.discard)), (.takeOver, .ask(.takeOver)),
             (.change, .change), (.makeDefault, .makeDefault), (.delete, .delete):
            true
        default: false
        }
    }
}

/// Where the template stands, as a channel's Environment says it: its words in the title's serif, after its glyph where it has one,
/// over what is said of it and, under them, each group of a build with where it stands, all on the one well; its words a header to VoiceOver.
private struct TemplateStanding: View {
    let glyph: StatusGlyph?
    let title: String
    let lines: [String]
    let build: [TemplateBuild.Group]
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                HStack(spacing: Look.Space.s) {
                    if let glyph { StatusGlyphView(glyph: glyph) }
                    Text(title).sailTitle(.heading).foregroundStyle(Color(look.text)).lineLimit(2)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(Array(build.enumerated()), id: \.offset) { place, group in
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                    Text(group.name).sailText(.small).foregroundStyle(Color(group.mark == .coming ? look.textTertiary : look.text))
                    Spacer(minLength: 0)
                    Text(NamedTemplateWords.mark(group.mark))
                        .sailText(.small.weighted(group.mark == .running || group.mark == .failed ? .semibold : .regular))
                        .foregroundStyle(Color(group.mark == .coming ? look.textTertiary : look.textSecondary))
                }
                .padding(.top, place == 0 ? Look.Space.s : 0)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Look.Space.l)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .padding(.horizontal, Look.Space.l)
        .padding(.top, Look.Space.s)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("template-standing")
    }
}

/// Save's note, on a fitted sheet: what changed, what saving does, and Save, which sends it. A note the server would refuse is said
/// here and not sent, as is why nothing can be sent; what the server says of one sent is said on the page.
struct TemplateNoteSheet: View {
    let held: TemplatePageHold
    @FocusState private var focused: Bool
    @Environment(\.look) private var look

    var body: some View {
        @Bindable var held = held
        VStack(alignment: .leading, spacing: Look.Space.m) {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                Text(NamedTemplateWords.whatChanged).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
                Text(NamedTemplateWords.saveSaid).sailText(.small).foregroundStyle(Color(look.textSecondary))
            }
            TextField("", text: $held.note, axis: .vertical)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .lineLimit(3, reservesSpace: true)
                .focused($focused)
                .padding(.horizontal, Look.Space.m)
                .padding(.vertical, Look.Space.s)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .accessibilityLabel(NamedTemplateWords.whatChanged)
                .accessibilityIdentifier("template-note")
            if let why = held.unsendable {
                TouchProblem(why, remedy: nil)
            } else if let refusal = held.model.refusal, case .ask(.save) = refusal.act {
                TouchProblem(refusal.problem.said, remedy: refusal.problem.remedy)
            }
            Button(action: held.save) { Text(NamedTemplateWords.saveVersion).frame(maxWidth: .infinity) }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(held.unsendable != nil)
                .accessibilityIdentifier("template-note-save")
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .sailSheet(.fitted(first: 260))
        .onAppear { focused = true }
    }
}
