import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// A thread's kept points (``ThreadCheckpointsVisit``), pushed over its sandbox: Keep in the bar; the person's own points, then Sail's
/// (before a turn, before a restore), each newest first, Sail's folded past a few with Show more. A row opens its point's sheet. Rows of
/// the list's shape while it is read; one quiet line where there are none; the server's refusal in its words, with Try again, or alone
/// where the server keeps no points of this sandbox (a Mac's own). Told the thread's checkpoints changed (`checkpoints.changed`, which
/// the hub hears), it reads them again, what it shows standing until the answer; a point deleted elsewhere while its sheet is up closes the sheet.
struct KeptScreen: View {
    private static let kinds: SessionStore.Changed = [.thread, .threads, .computers, .connection]

    let session: PhoneSession
    let thread: String
    let hub: KeptHub
    @State private var visit: ThreadCheckpointsVisit?
    @State private var showsAll = false
    @State private var keeping: Bool
    @State private var shown: KeptPoint?
    @State private var launch: KeptLaunch?
    @State private var arrived = false
    /// The sheet a launch asks for was opened: once, however often the list is read again.
    @State private var opened = false
    @Environment(\.look) private var look
    @Environment(\.threadIsOnTop) private var onTop
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, thread: String, hub: KeptHub, launch: KeptLaunch? = nil) {
        self.session = session
        self.thread = thread
        self.hub = hub
        _keeping = State(initialValue: launch == .keep)
        _launch = State(initialValue: launch == .keep ? nil : launch)
    }

    var body: some View {
        let _ = session.watch(Self.kinds)
        let held = session.store.held(thread: thread)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let visit {
                    listed(visit)
                } else {
                    loading
                }
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: visit.map { KeptStep($0.list) })
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(look.ground).ignoresSafeArea())
        .pageHead(CheckpointWords.title, thread: held.map { ThreadWords.title($0.title) })
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { keeping = true } label: { Text(CheckpointWords.keep).sailText(.labelStrong) }
                    .disabled(visit == nil)
                    .accessibilityIdentifier("kept-keep")
            }
        }
        .sheet(isPresented: $keeping) {
            if let visit { KeepSheet(visit: visit) }
        }
        .sheet(item: $shown) { point in
            if let visit {
                PointSheet(session: session, thread: thread, visit: visit, hub: hub, point: point, launch: launch) { seeChanges(since: point) }
            }
        }
        .onAppear {
            hub.watch(session)
            visit = visit ?? hub.points(thread)
        }
        .onChange(of: visit?.list) { _, list in
            openLaunched(list)
            closeGone(list)
        }
        .onChange(of: onTop, initial: true) { _, top in
            if top, session.store.held(thread: thread) == nil { session.store.open(thread: thread) }
        }
        .onDisappear { hub.leave(thread) }
        .accessibilityIdentifier("kept-page")
    }

    private var loading: some View {
        TouchLoader([.subHead, .page(glyph: true), .page(glyph: true), .subHead, .page(glyph: true), .page(glyph: true)], waitsOn: "Waiting for the server", said: KeptWords.reading) {
            arrived = true
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.l)
    }

    @ViewBuilder
    private func listed(_ visit: ThreadCheckpointsVisit) -> some View {
        switch visit.list {
        case .reading:
            loading
        case let .unkept(words):
            PageLine(words: words).accessibilityIdentifier("kept-unkept")
        case let .failed(words):
            PageLine(words: words, error: true).accessibilityIdentifier("kept-refused")
            Button(Said.tryAgain) { visit.tryAgain() }
                .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                .fixedSize()
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.m)
        case let .listed(points):
            let list = CheckpointList(points, showsAll: showsAll, now: Date())
            if list.isEmpty {
                PageLine(words: CheckpointWords.empty).padding(.top, Look.Space.s).accessibilityIdentifier("kept-empty")
            } else {
                rows(list, points: points)
            }
        }
    }

    @ViewBuilder
    private func rows(_ list: CheckpointList, points: [Checkpoint]) -> some View {
        if !list.yours.isEmpty {
            SectionHead(title: CheckpointWords.yours)
            ForEach(list.yours) { row in pointRow(row, points: points) }
        }
        if !list.automatic.isEmpty {
            SectionHead(title: CheckpointWords.automatic)
            ForEach(list.automatic) { row in pointRow(row, points: points) }
            if list.hidden > 0 {
                Button { showsAll = true } label: {
                    Text(CheckpointWords.showMore(list.hidden))
                        .sailText(.label)
                        .foregroundStyle(Color(look.textSecondary))
                        .padding(.leading, Look.Space.xl + PageMeasure.glyph + Look.Space.m)
                        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.row)
                .accessibilityIdentifier("kept-show-more")
            }
        }
    }

    private func pointRow(_ row: CheckpointRow, points: [Checkpoint]) -> some View {
        Button {
            if let point = points.first(where: { $0.id == row.id }) { shown = KeptPoint(checkpoint: point) }
        } label: {
            PageRow(symbol: .clock, title: row.title, detail: row.when) { Chevron() }
        }
        .buttonStyle(.row)
        .transition(TouchLoader.arrival(arrived))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("kept-row")
    }

    /// A point's sheet up whose point the list no longer holds (deleted elsewhere) goes, quietly.
    private func closeGone(_ list: ThreadCheckpointsVisit.List?) {
        guard let point = shown, case let .listed(points)? = list, !points.contains(where: { $0.id == point.id }) else { return }
        shown = nil
    }

    /// See what changed since: the point's sheet goes and the page of its changed files is pushed over Kept.
    private func seeChanges(since point: KeptPoint) {
        shown = nil
        shell?.push(.keptChanges(thread: thread, checkpoint: point.id))
    }

    /// A launch that asks for a point's sheet opens the newest point's once the list is read.
    private func openLaunched(_ list: ThreadCheckpointsVisit.List?) {
        guard launch != nil, !opened, shown == nil, case let .listed(points)? = list, let newest = points.max(by: { $0.createdAt < $1.createdAt }) else { return }
        opened = true
        shown = KeptPoint(checkpoint: newest)
    }
}

/// The list's step, which the page eases between: read, listed, refused.
private enum KeptStep: Equatable {
    case reading, listed, failed

    init(_ list: ThreadCheckpointsVisit.List) {
        switch list {
        case .reading: self = .reading
        case .listed: self = .listed
        case .failed, .unkept: self = .failed
        }
    }
}

/// A point a sheet is opened for.
struct KeptPoint: Identifiable, Equatable {
    let checkpoint: Checkpoint

    var id: String {
        checkpoint.id
    }
}

/// Keep: a sheet as tall as what it holds, its title, what keeping does, one field for an optional name, and Keep in ink, busy in
/// place while it is on its way; a refusal (the sandbox not running, too many kept) in the server's words in place. Done, it goes.
struct KeepSheet: View {
    let visit: ThreadCheckpointsVisit
    @State private var name = ""
    @FocusState private var naming: Bool
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let outcome = visit.outcome(.keep)
        let busy = outcome == .underWay
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(KeptWords.keepTitle)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            Text(KeptWords.keepBody)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            TextField(KeptWords.name, text: $name)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .focused($naming)
                .submitLabel(.done)
                .onSubmit(keep)
                .padding(.horizontal, Look.Space.m)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                .disabled(busy)
                .accessibilityIdentifier("keep-name")
            if let refusal = KeptWords.refusal(outcome) {
                Text(refusal).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("keep-refusal")
            }
            HStack(spacing: Look.Space.s) {
                Button(SandboxPageWords.cancel) { dismiss() }
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look))
                    .disabled(busy)
                Button(action: keep) {
                    BusyLabel(CheckpointWords.keep, busy: busy, saying: CheckpointWords.keeping).frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(busy)
                .accessibilityIdentifier("keep-confirm")
            }
            .padding(.top, Look.Space.xs)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .easesSteps(on: outcome)
        .sailSheet(.fitted(first: KeptMeasure.keep))
        .haptic(.done, trigger: outcome == .done) { _, done in done }
        .haptic(.refused, trigger: KeptWords.refusal(outcome)) { _, words in words != nil }
        .interactiveDismissDisabled(busy)
        .onChange(of: outcome) { _, now in
            if now == .done {
                visit.dismiss(.keep)
                dismiss()
            }
        }
        .onDisappear { visit.dismiss(.keep) }
        .accessibilityIdentifier("keep-sheet")
    }

    private func keep() {
        guard visit.outcome(.keep) != .underWay else { return }
        naming = false
        visit.keep(label: name)
    }
}

/// One kept point: its name; when it was kept and how many files changed since, the count joining once read in the room held for it;
/// See what changed since, which pushes the page of those files, offered unless nothing changed; what restoring does; and its two
/// acts: Delete, quiet in the error's ink, which asks again in place before it deletes; Restore in ink. A restore refused while an
/// agent works eases to the step that says so, with Stop and restore. Each busy in place while on its way; a refusal said in the
/// server's words; done, the sheet goes and the list shows what the server kept of the present. What changed since is read once as
/// the sheet shows, and let go as it goes unless its page is shown.
struct PointSheet: View {
    let session: PhoneSession
    let thread: String
    let visit: ThreadCheckpointsVisit
    let hub: KeptHub
    let point: KeptPoint
    let launch: KeptLaunch?
    let seeChanges: () -> Void
    @State private var changes: CheckpointChangesRead?
    @State private var confirming = false
    @State private var launched = false
    /// Stop and restore was pressed: the working step stays while that restore is on its way.
    @State private var interrupting = false
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let id = point.checkpoint.id
        let restore = visit.outcome(.restore(id))
        let delete = visit.outcome(.delete(id))
        let step = PointStep(restore: restore, delete: delete, confirming: confirming, interrupting: interrupting)
        let since = PointSince(changes?.points[id])
        VStack(alignment: .leading, spacing: Look.Space.m) {
            switch step {
            case .working: working(restore: restore)
            case .confirming: confirmingDelete(delete: delete)
            case .point: about(restore: restore, delete: delete)
            }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .easesSteps(on: PointShape(step: step, offersChanges: since.offersChanges))
        .sailSheet(.fitted(first: KeptMeasure.point))
        .haptic(.done, trigger: restore == .done || delete == .done) { _, done in done }
        .haptic(.refused, trigger: KeptWords.refusal(restore) ?? KeptWords.refusal(delete)) { _, words in words != nil }
        .interactiveDismissDisabled(restore == .underWay || delete == .underWay)
        .onChange(of: restore == .done || delete == .done) { _, done in
            if done { dismiss() }
        }
        .onChange(of: restore == .underWay) { _, under in
            if !under { interrupting = false }
        }
        .onAppear {
            let read = changes ?? hub.changes(thread)
            changes = read
            read.read(id)
            launchAct()
        }
        .onDisappear {
            visit.dismiss(.restore(id))
            visit.dismiss(.delete(id))
            hub.leave(thread, changesSince: id)
        }
        .accessibilityIdentifier("point-sheet")
    }

    @ViewBuilder
    private func about(restore: ThreadCheckpointsVisit.Outcome?, delete: ThreadCheckpointsVisit.Outcome?) -> some View {
        let row = CheckpointRow(point.checkpoint, now: Date(), timeZone: .current)
        let since = PointSince(changes?.points[point.checkpoint.id])
        VStack(alignment: .leading, spacing: 0) {
            Text(row.title)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
            KeptLine(when: CheckpointWords.kept(row.when), since: since)
        }
        if since.offersChanges {
            SeeChangesRow(press: seeChanges).arrives()
        }
        Text(CheckpointWords.restoreNote)
            .sailText(.body)
            .foregroundStyle(Color(look.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
        if let refusal = KeptWords.refusal(restore) ?? KeptWords.refusal(delete) {
            Text(refusal).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("point-refusal")
        }
        HStack(spacing: Look.Space.s) {
            Button(CheckpointWords.delete) { confirming = true }
                .buttonStyle(CardButtonStyle(kind: .destructive, look: look))
                .disabled(restore == .underWay)
                .accessibilityIdentifier("point-delete")
            Button { visit.restore(point.checkpoint.id) } label: {
                BusyLabel(CheckpointWords.restore, busy: restore == .underWay, saying: CheckpointWords.restoring).frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(kind: .primary, look: look))
            .disabled(restore == .underWay)
            .accessibilityIdentifier("point-restore")
        }
        .padding(.top, Look.Space.xs)
    }

    @ViewBuilder
    private func confirmingDelete(delete: ThreadCheckpointsVisit.Outcome?) -> some View {
        let busy = delete == .underWay
        Text(KeptWords.deleteTitle)
            .sailTitle(.heading)
            .foregroundStyle(Color(look.text))
            .accessibilityAddTraits(.isHeader)
        Text(KeptWords.deleteBody)
            .sailText(.body)
            .foregroundStyle(Color(look.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
        if let refusal = KeptWords.refusal(delete) {
            Text(refusal).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: Look.Space.s) {
            Button(SandboxPageWords.cancel) {
                visit.dismiss(.delete(point.checkpoint.id))
                confirming = false
            }
            .buttonStyle(CardButtonStyle(kind: .secondary, look: look))
            .disabled(busy)
            Button { visit.delete(point.checkpoint.id) } label: {
                BusyLabel(CheckpointWords.delete, busy: busy, saying: CheckpointWords.deleting).frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(kind: .destructivePrimary, look: look))
            .disabled(busy)
            .accessibilityIdentifier("point-delete-confirm")
        }
        .padding(.top, Look.Space.xs)
    }

    @ViewBuilder
    private func working(restore: ThreadCheckpointsVisit.Outcome?) -> some View {
        let busy = restore == .underWay
        Text(KeptWords.working(session.store.held(thread: thread)?.turn?.agent))
            .sailTitle(.heading)
            .foregroundStyle(Color(look.text))
            .accessibilityAddTraits(.isHeader)
        Text(CheckpointWords.interruptNote)
            .sailText(.body)
            .foregroundStyle(Color(look.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: Look.Space.s) {
            Button(SandboxPageWords.cancel) { dismiss() }
                .buttonStyle(CardButtonStyle(kind: .secondary, look: look))
                .disabled(busy)
            Button {
                interrupting = true
                visit.restore(point.checkpoint.id, interrupt: true)
            } label: {
                BusyLabel(CheckpointWords.stopAndRestore, busy: busy, saying: CheckpointWords.restoring).frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(kind: .primary, look: look))
            .disabled(busy)
            .accessibilityIdentifier("point-stop-and-restore")
        }
        .padding(.top, Look.Space.xs)
    }

    /// What a launch asks of the sheet as it opens: its delete asked, or its restore pressed.
    private func launchAct() {
        guard !launched else { return }
        launched = true
        switch launch {
        case .deleting?: confirming = true
        case .restoring?: visit.restore(point.checkpoint.id)
        case .keep?, .point?, nil: break
        }
    }
}

/// What a point's sheet says of the files changed since it, as their read stands: being read (its room held), how many, or nothing
/// where the read failed (its page says why).
struct PointSince: Equatable {
    /// The words after when it was kept: "12 files changed since"; a stand-in of their shape while read; nil where unknown.
    let words: String?
    let reading: Bool
    /// Whether See what changed since is offered: unless the server said nothing changed.
    let offersChanges: Bool

    init(_ state: CheckpointChangesRead.State?) {
        switch state {
        case let .read(since)?:
            words = since.said
            reading = false
            offersChanges = !since.isEmpty
        case .failed?:
            (words, reading, offersChanges) = (nil, false, true)
        case .gone?:
            (words, reading, offersChanges) = (nil, false, false)
        case .reading?, nil:
            (words, reading, offersChanges) = (CheckpointWords.changed(12), true, true)
        }
    }
}

/// When a point was kept, then how many files changed since, apart so the count can stand in its own shape while it is read; on two
/// lines where one does not hold them. One element to VoiceOver.
private struct KeptLine: View {
    let when: String
    let since: PointSince
    @Environment(\.look) private var look

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                part(when)
                if let words = since.words {
                    part(" · ")
                    part(words).wordsSkeleton(since.reading)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                part(when)
                if let words = since.words { part(words).wordsSkeleton(since.reading) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(since.reading ? when : [when, since.words].compactMap(\.self).joined(separator: ", "))
        .accessibilityIdentifier("point-kept-line")
    }

    private func part(_ words: String) -> some View {
        Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(1).fixedSize()
    }
}

/// See what changed since: a row of the sheet, its glyph in the page rows' column, a finger's height, opening the page of the files.
private struct SeeChangesRow: View {
    let press: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: press) {
            HStack(spacing: Look.Space.m) {
                Image(systemName: Symbol.document.rawValue)
                    .sailSymbol(.m)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: PageMeasure.glyph)
                    .accessibilityHidden(true)
                Text(CheckpointWords.seeChanges)
                    .sailText(.label.weighted(.medium))
                    .foregroundStyle(Color(look.text))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Chevron()
            }
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row(.reaching))
        .accessibilityIdentifier("point-see-changes")
    }
}

/// Which step a point's sheet stands at: the point, its delete asked again, or an agent working in the way of its restore (which
/// stays while Stop and restore, `interrupting`, is on its way, busy in place).
enum PointStep: Equatable {
    case point, confirming, working

    init(restore: ThreadCheckpointsVisit.Outcome?, delete: ThreadCheckpointsVisit.Outcome?, confirming: Bool, interrupting: Bool = false) {
        if case .turnOpen? = restore {
            self = .working
        } else if interrupting, restore == .underWay {
            self = .working
        } else if confirming {
            self = .confirming
        } else {
            self = .point
        }
    }
}

/// The words of Kept's pages and sheets that the kit's do not say, each once.
enum KeptWords {
    static let reading = "Reading the restore points"
    static let keepTitle = "Keep this point", keepBody = "Sail keeps every file of this sandbox as it is now, to come back to.", name = "Name (optional)"
    static let deleteTitle = "Delete this point?", deleteBody = "It can’t be brought back. The files as they are now stay."

    /// Who is working, as the thread's open turn names its agent; "An agent" where none is named.
    static func working(_ agent: String?) -> String {
        CheckpointWords.working(agent.map(EnvironmentWords.agent) ?? "An agent")
    }

    /// An act refused, or whose answer never came, in words; nothing while it is under way, done or refused for an open turn.
    static func refusal(_ outcome: ThreadCheckpointsVisit.Outcome?) -> String? {
        switch outcome {
        case let .refused(words)?, let .unconfirmed(words)?: words
        case .underWay?, .done?, .turnOpen?, nil: nil
        }
    }
}

/// What a point's sheet eases between: its step, and whether it offers See what changed since.
private struct PointShape: Equatable {
    let step: PointStep
    let offersChanges: Bool
}

enum KeptMeasure {
    /// The sheets' heights before they are measured.
    static let keep = 300.0, point = 330.0
}
