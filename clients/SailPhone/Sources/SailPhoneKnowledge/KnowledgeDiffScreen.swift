import SailAPI
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What changed in a knowledge file from one revision to another (WIRE.md 4zu), the server's hunks drawn as a workspace file's diff is
/// (the phone's own hunk view: numbers before and now, an added line on the quiet fill, a removed one struck through): the file's name
/// over what it is in the bar ("Their change" from the editor's notice of someone else's write; who wrote a version and when, from its
/// history), how many lines were added and removed under it. Read once as it shows; lines of the page's shape while it is read.
///
/// A version opened from the history, where it may be restored (``KnowledgeVersion/restores``, and ``KnowledgeRestore/offered(seen:)``:
/// no newer revision than the history listed was told since), has More at the bar's end holding Restore this version, asked first in
/// words that say whether anything goes (at the server's cap the oldest kept version does): it writes that version back as the file's
/// newest over the newest the history showed (WIRE.md 4zw AA2, 4zy AC1), busy in place, and on success the page goes back to the file's
/// page already under it, at its new revision. Where the file moved on since, nothing is restored: the notice under the bar says who
/// changed it while the person was looking, with See their change, the file's pages and history read it again, and Restore is not
/// offered again here. Any other refusal is said under the bar in the server's words. The file's first version, diffed against nothing,
/// is said as an added file. Its name follows a rename the hub was told of.
struct KnowledgeDiffScreen: View {
    let hub: KnowledgeHub
    let file: String
    let path: String
    let from: Int
    let to: Int
    /// The version shown, from a file's history: the file and what its history said of it. Nil for someone else's change.
    let version: (file: KnowledgeFileName, shown: KnowledgeVersion)?
    let launch: KnowledgeLaunch
    @State private var facts: DiffFacts?
    @State private var failure: String?
    @State private var asksRestore = false
    @State private var restore: KnowledgeRestore?
    @State private var launched = false
    /// The skeleton of the read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toasts) private var toasts

    init(
        hub: KnowledgeHub, file: String, path: String, from: Int, to: Int, version: (file: KnowledgeFileName, shown: KnowledgeVersion)? = nil,
        launch: KnowledgeLaunch = KnowledgeLaunch()
    ) {
        self.hub = hub
        self.file = file
        self.path = path
        self.from = from
        self.to = to
        self.version = version
        self.launch = launch
        _restore = State(initialValue: version.map { (named: (file: KnowledgeFileName, shown: KnowledgeVersion)) -> KnowledgeRestore in
            KnowledgeRestore(revision: named.shown.to, newest: named.shown.newest)
        })
    }

    var body: some View {
        let name = DiffFacts.split(hub.seen.path(file) ?? path).name
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let facts {
                    Group {
                        if let summary = KnowledgeWords.change(facts, from: from, to: to) {
                            Text(summary)
                                .sailText(.small)
                                .foregroundStyle(Color(look.textSecondary))
                                .padding(.horizontal, Look.Space.xl)
                                .accessibilityIdentifier("knowledge-diff-summary")
                        }
                        switch facts.body {
                        case let .hunks(hunks): ForEach(hunks) { HunkView(hunk: $0) }
                        case let .none(words), let .tooLarge(words): PageLine(words: words)
                        }
                    }
                    .transition(TouchLoader.arrival(arrived))
                } else if let failure {
                    Group {
                        PageLine(words: failure, error: true)
                        Button(Said.tryAgain) { Task { await load() } }
                            .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                            .fixedSize()
                            .padding(.horizontal, Look.Space.xl)
                            .padding(.top, Look.Space.m)
                    }
                    .transition(TouchLoader.arrival(arrived))
                } else {
                    TouchLoader(Array(repeating: .list(level: 0, glyph: false), count: 8), waitsOn: "Waiting for the server", said: KnowledgeWords.readingDiff) { arrived = true }
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.m)
                }
            }
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) { told }
        .easesSteps(on: restore?.notice)
        .onChange(of: restore?.notice) { _, notice in
            guard let notice, launch.seesChange else { return }
            see(notice)
        }
        .background(Color(look.ground).ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { bar(name) }
        .confirmationDialog(KnowledgeWords.restoreAsk, isPresented: $asksRestore, titleVisibility: .visible) {
            Button(KnowledgeWords.restoreButton) { ask() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(KnowledgeWords.restoreNote(capped: version?.shown.capped == true, oldest: from == 0))
        }
        .task {
            if facts == nil { await load() }
            guard !launched, restorable else { return }
            launched = true
            if launch.restores { ask() } else if launch.restoreAsked { asksRestore = true }
        }
        .accessibilityIdentifier("knowledge-diff-page")
    }

    /// What the restore was told, under the bar: someone else's change while the person looked, or the server's refusal.
    @ViewBuilder private var told: some View {
        if let notice = restore?.notice {
            KnowledgeNoticeView(notice: notice) { see(notice) }
                .padding(.horizontal, Look.Space.l)
                .padding(.top, Look.Space.xs)
                .padding(.bottom, Look.Space.s)
                .background(Color(look.ground))
        } else if let refusal = restore?.refusal {
            PageLine(words: refusal, error: true).padding(.bottom, Look.Space.s).accessibilityIdentifier("knowledge-restore-refused")
        }
    }

    /// Their change: what the file became from the newest the person was shown to the revision it is at.
    private func see(_ notice: KnowledgeNotice) {
        shell?.push(.knowledge(.diff(file: file, path: notice.now ?? hub.seen.path(file) ?? path, from: notice.from, to: notice.to)))
    }

    private var restoring: Bool {
        restore?.step == .restoring
    }

    @ToolbarContentBuilder private func bar(_ name: String) -> some ToolbarContent {
        KnowledgeHead(title: name, detail: version?.shown.detail ?? KnowledgeWords.theirChange)
        if restorable || restoring {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(KnowledgeWords.restore, systemImage: Symbol.routine.rawValue) { asksRestore = true }
                        .accessibilityIdentifier("knowledge-restore")
                } label: {
                    BarSymbol.more.image.busy(restoring, side: TouchBusyMark.bar)
                }
                .disabled(restoring)
                .tip(KnowledgeWords.more)
                .accessibilityLabel(restoring ? KnowledgeWords.restoring : KnowledgeWords.more)
                .accessibilityIdentifier("knowledge-version-more")
            }
        }
    }

    /// Whether Restore is offered: a version the history said may be restored, while ``KnowledgeRestore/offered(seen:)`` holds.
    private var restorable: Bool {
        guard let version, version.shown.restores, let restore else { return false }
        return restore.offered(seen: hub.seen.revision(file))
    }

    /// Writes this version back as the newest over the newest shown; once it took, a toast says so and, where this page is still on top,
    /// it goes back to the file's page under it (from anywhere else the person went, nothing moves). Refused for its revision, nothing is
    /// restored and the change is told here, or by a toast where the person has left this page; any other refusal likewise.
    private func ask() {
        guard let shown = version, shown.shown.restores, restore?.revision == to, let client = hub.reach() else { return }
        let named = shown.file
        let page = PhoneDestination.knowledge(.version(named, shown.shown))
        guard let sent = restore?.send(seen: hub.seen.revision(file)) else { return }
        let endpoint: Endpoint<KnowledgeSaved>
        do throws(SailError) {
            endpoint = try .restoreKnowledge(named.id, revision: sent.revision, expectedRevision: sent.over)
        } catch {
            restore?.refused(KnowledgeSaid.words(error))
            return
        }
        Task {
            do throws(SailError) {
                switch try await client.writeKnowledge(endpoint) {
                case let .saved(restored):
                    restore?.restored()
                    hub.saved(restored)
                    Haptic.play(.done)
                    if Self.onTop(page, in: shell), !Self.backToFile(named, in: shell) { dismiss() }
                    toasts?.show(KnowledgeToastWords.restored)
                case let .conflict(conflict):
                    let now = await hub.reread(named.id, from: sent.over, to: conflict.currentRevision)
                    restore?.conflicted(conflict, path: hub.seen.path(file) ?? path, now: now.file, changed: now.changed)
                    hub.outdated(named.id, at: conflict.currentRevision)
                    Haptic.play(.refused)
                    if !Self.onTop(page, in: shell) { notRestored(KnowledgeWords.changedIt(conflict.updatedByName)) }
                }
            } catch {
                restore?.refused(KnowledgeSaid.words(error))
                Haptic.play(.refused)
                if !Self.onTop(page, in: shell) { notRestored(KnowledgeSaid.words(error)) }
            }
        }
    }

    /// A restore that did not take, said by a toast once the person has left its page: "Couldn't restore pricing.md. Ada changed it."
    private func notRestored(_ words: String) {
        toasts?.show(KnowledgeToastWords.notRestored(DiffFacts.split(hub.seen.path(file) ?? path).name, words))
    }

    /// Whether `page` is the one on top of the tab shown; with no shell (a page shown alone), it is.
    static func onTop(_ page: PhoneDestination, in shell: PhoneShellModel?) -> Bool {
        shell.map { (held: PhoneShellModel) -> Bool in held.isOnTop(page, in: held.tab) } ?? true
    }

    /// Goes back to `named`'s page where it stands under this one, never pushing another; whether it did.
    @discardableResult
    static func backToFile(_ named: KnowledgeFileName, in shell: PhoneShellModel?) -> Bool {
        let page = PhoneDestination.knowledge(.file(named.scope, id: named.id))
        guard let shell, shell.holds(page) else { return false }
        shell.push(page)
        return true
    }

    private func load() async {
        guard let client = hub.reach() else { return }
        failure = nil
        do throws(SailError) {
            facts = DiffFacts(knowledge: try await client.send(.knowledgeDiff(file, from: from, to: to)))
        } catch {
            failure = KnowledgeSaid.words(error)
        }
    }
}
