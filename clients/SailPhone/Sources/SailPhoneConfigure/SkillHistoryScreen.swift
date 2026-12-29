import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchEditor
import SailTouchLook
import SwiftUI

/// Who made a skill's versions, as the store can name them: the person, the members of the channels held, and the skill's last writer.
@MainActor
enum SkillAuthorsHeld {
    static func of(_ store: SessionStore, skill: Skill?) -> SkillAuthors {
        var names: [String: String] = [:]
        for member in store.members.values.joined() where names[member.id] == nil { names[member.id] = member.name }
        if let by = skill?.updatedBy, let name = skill?.updatedByName { names[by] = name }
        return SkillAuthors(me: store.me?.person.id, names: names)
    }
}

/// A skill's history (``SkillHistory``), from ⋯ on its page: "History" over the skill's name in the bar, its versions newest first, no
/// rules between them, each "Version 3" over who made it and when, the current one marked; each opens its text. Read as it shows and
/// again as the skill's version changes; its shape stands while it is read.
struct SkillHistoryScreen: View {
    let session: PhoneSession
    let skill: String
    @State private var holds: ConfigureHolds
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, skill: String) {
        self.session = session
        self.skill = skill
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.skills.foundations))
    }

    var body: some View {
        Watching(session, [.skills, .me]) { store in
            let key = SkillPage.scope(of: skill, in: store).map { SkillKey($0, id: skill) }
            let held = key.flatMap { store.skill($0) }
            let history = SkillHistory(key.flatMap { store.skillVersions[$0]?.read }, current: held?.version, authors: SkillAuthorsHeld.of(store, skill: held), now: Date())
            list(history, key: key)
                .barTitle(SkillFormWords.history, detail: held?.name)
                .onChange(of: key, initial: true) { _, key in if let key { store.readSkillVersions(key) } }
                .onChange(of: held?.version) { _, _ in if let key { store.readSkillVersions(key) } }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .onAppear { holds.appear() }
        .onDisappear { holds.disappear() }
        .accessibilityIdentifier("skill-history-page")
    }

    private func list(_ history: SkillHistory, key: SkillKey?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Group {
                    switch history.state {
                    case .reading: EmptyView()
                    case let .failed(words, again):
                        ConfigureLack(title: SkillFormWords.historyUnread, words: words, retry: again ? { if let key { session.store.readSkillVersions(key) } } : nil)
                    case .listed:
                        ForEach(history.rows) { row in
                            Button { shell?.push(.configure(.skillVersion(skill, version: row.id))) } label: { SkillVersionRow(row: row) }
                                .buttonStyle(.row(id: "skill-version-\(row.id)"))
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isButton)
                                .accessibilityIdentifier("skill-version-\(row.id)")
                        }
                    }
                }
                .configureLoader(reading: history.state == .reading, rows: 4, said: SkillFormWords.readingHistory)
            }
            .padding(.top, Look.Space.xs)
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// One version in a skill's history: "Version 3" over who made it and when, Current at its end where it is the skill's now, and the
/// chevron of the text it opens.
private struct SkillVersionRow: View {
    let row: SkillHistory.Row
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title).sailText(.label).foregroundStyle(Color(look.text)).lineLimit(1)
                Text(row.detail).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.current {
                Text(SkillVersionWords.current).sailText(.small).foregroundStyle(Color(look.textTertiary))
            }
            Chevron()
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, Look.Space.xs)
        .frame(minHeight: Look.Size.rowTwoLine)
        .contentShape(Rectangle())
    }
}

enum SkillVersionWords {
    static let current = "Current"
}

/// One version of a skill (``SkillVersionPage``), from its history: "Version 2" over who made it and when, its name and line then and
/// its text as a document (its text alone: the app's diff view draws the server's hunks, and the wire diffs no skill). For one who may
/// write the skill and a version not its current one, More holds Roll back to this version, asked first in words that say the version
/// it becomes; busy in place while it goes, and once it took the page goes back to the history with a toast. A refusal is said under
/// the bar in the server's words.
struct SkillVersionScreen: View {
    let session: PhoneSession
    let skill: String
    let version: Int
    let standing: @MainActor () -> AgentsStanding
    let launch: SkillLaunch
    @State private var holds: ConfigureHolds
    @State private var asks = false
    @State private var launched = false
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toasts) private var toasts

    init(session: PhoneSession, skill: String, version: Int, standing: @escaping @MainActor () -> AgentsStanding, launch: SkillLaunch = SkillLaunch()) {
        self.session = session
        self.skill = skill
        self.version = version
        self.standing = standing
        self.launch = launch
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.skills.foundations))
    }

    var body: some View {
        Watching(session, [.skills, .me]) { store in
            let key = SkillPage.scope(of: skill, in: store).map { SkillKey($0, id: skill) }
            let held = key.flatMap { store.skill($0) }
            let shown = key.flatMap { store.skillVersions[$0]?.read.value?.first { $0.version == version } }
            let page = shown.map { (found: SkillVersion) -> SkillVersionPage in
                SkillVersionPage(found, current: held?.version, may: SkillMay(key?.scope ?? .company, standing: standing()), authors: SkillAuthorsHeld.of(store, skill: held), now: Date())
            }
            let write = key.flatMap { store.skillWrites[$0] }
            content(page, write: write)
                .barTitle(page?.title ?? SkillFormWords.version(version), detail: page?.detail)
                .toolbar {
                    if let page, page.rollsBack {
                        ToolbarItem(placement: .topBarTrailing) { more(busy: Self.rolling(write), blocked: write?.underWay == true) }
                    }
                }
                .confirmationDialog(page?.ask ?? "", isPresented: $asks, titleVisibility: .visible) {
                    Button(SkillFormWords.rollBack) { if let key, store.skillWrites[key]?.underWay != true { store.write(.rollBack(version), skill: key) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(page?.note ?? "")
                }
                .onChange(of: key, initial: true) { _, key in
                    if let key, store.skillVersions[key]?.read.value == nil { store.readSkillVersions(key) }
                }
                .onChange(of: page?.rollsBack == true, initial: true) { _, offered in
                    if offered, launch.rollsBack, !launched { (launched, asks) = (true, true) }
                }
                .onChange(of: write) { _, write in landed(write) }
                .haptic(.refused, trigger: Self.refused(write)) { _, refused in refused }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .onAppear { holds.appear() }
        .onDisappear {
            holds.disappear()
            letGoFailedRollBack()
        }
        .accessibilityIdentifier("skill-version-page")
    }

    /// Whether the roll back was refused: its words stand on the page.
    private static func refused(_ write: SkillWrite?) -> Bool {
        guard case .rollBack = write?.kind, case .failed = write?.outcome else { return false }
        return true
    }

    private static func rolling(_ write: SkillWrite?) -> Bool {
        guard let write, write.underWay, case .rollBack = write.kind else { return false }
        return true
    }

    /// A roll back that failed is let go as the page goes, so its refusal does not come back on the next visit.
    private func letGoFailedRollBack() {
        guard let scope = SkillPage.scope(of: skill, in: session.store) else { return }
        let key = SkillKey(scope, id: skill)
        guard let write = session.store.skillWrites[key], case .rollBack = write.kind, case .failed = write.outcome else { return }
        session.store.letGo(skillWrite: key)
    }

    private func more(busy: Bool, blocked: Bool) -> some View {
        Menu {
            Button(SkillFormWords.rollBack, systemImage: Symbol.routine.rawValue) { asks = true }
                .disabled(blocked)
                .accessibilityIdentifier("skill-roll-back")
        } label: {
            BarSymbol.more.image.busy(busy, side: TouchBusyMark.bar)
        }
        .disabled(busy)
        .tip(SkillFormWords.more)
        .accessibilityLabel(busy ? SkillFormWords.rollingBack : SkillFormWords.more)
        .accessibilityIdentifier("skill-version-more")
    }

    private func content(_ page: SkillVersionPage?, write: SkillWrite?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MarkdownGap.block) {
                if case let .failed(error)? = write?.outcome, case .rollBack = write?.kind {
                    PageLine(words: SkillFormWords.refusal(error), error: true).accessibilityIdentifier("skill-roll-back-refused")
                }
                Group {
                    if let page {
                        Text(page.name).sailTitle(.heading).foregroundStyle(Color(look.text))
                        if let description = page.description {
                            Text(description).sailText(.body).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(SkillFormWords.textAlone).sailText(.small).foregroundStyle(Color(look.textTertiary))
                        let blocks = MessageBlocks.split(page.text)
                        ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in DocumentBlockView(block, first: index == 0).equatable() }
                    }
                }
                .configureLoader(reading: page == nil, rows: 4, said: SkillFormWords.readingHistory)
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.xxl)
            .textSelection(.enabled)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// A roll back that took: let go, said by a toast, and the page goes back to the history.
    private func landed(_ write: SkillWrite?) {
        guard let write, case .rollBack = write.kind, case .done = write.outcome else { return }
        session.store.letGo(skillWrite: write.key)
        Haptic.play(.done)
        toasts?.show(SkillFormWords.rolledBack)
        dismiss()
    }
}
