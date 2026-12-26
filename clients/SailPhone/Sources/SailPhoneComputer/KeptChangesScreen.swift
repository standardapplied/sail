import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// The files of a thread's computer changed since one of its kept points (``CheckpointChangesRead``, WIRE.md 4zt Y1), pushed over
/// Kept from the point's sheet: "Changed since" in the bar over the point's name; the files under Changed and how many changed in all,
/// each its name over its folder with the mark of how it changed, as Files' Changed draws it, opening what changed in it since the
/// point; and, in the quiet foot, that the list is partial where the server listed fewer than changed. It draws the answer the sheet
/// read, asking nothing first; rows of the list's shape while it is read; one quiet line where nothing changed; a failure in the
/// server's words, with Try again. Told the thread's checkpoints changed, it reads again, what it shows standing until the answer.
struct KeptChangesScreen: View {
    private static let kinds: SessionStore.Changed = [.thread, .threads, .connection]

    let session: PhoneSession
    let thread: String
    /// The point's id.
    let checkpoint: String
    let hub: KeptHub
    @State private var changes: CheckpointChangesRead?
    @State private var points: ThreadCheckpointsVisit?
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.threadIsOnTop) private var onTop

    var body: some View {
        let _ = session.watch(Self.kinds)
        let held = changes?.points[checkpoint]
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                switch held {
                case let .read(since)?: listed(since)
                case let .failed(words)?: failed(words)
                case .reading?, .gone?, nil: loading
                }
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: Self.step(held))
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(look.surface).ignoresSafeArea())
        .pageHead(CheckpointWords.changedTitle, thread: pointName)
        .onAppear {
            hub.watch(session)
            let read = changes ?? hub.changes(thread)
            changes = read
            points = points ?? hub.points(thread)
            read.read(checkpoint)
        }
        .onChange(of: Self.gone(held, from: points?.list, checkpoint: checkpoint)) { _, gone in
            if gone { shell?.pop(.keptChanges(thread: thread, checkpoint: checkpoint)) }
        }
        .onChange(of: onTop, initial: true) { _, top in
            if top, session.store.held(thread: thread) == nil { session.store.open(thread: thread) }
        }
        .onDisappear { hub.leave(thread, changesSince: checkpoint) }
        .accessibilityIdentifier("kept-changes-page")
    }

    /// The step the page eases between: read, read with nothing, refused, being read.
    static func step(_ held: CheckpointChangesRead.State?) -> Int {
        switch held {
        case let .read(since)?: since.isEmpty ? 1 : 0
        case .failed?: 2
        case .reading?, .gone?, nil: 3
        }
    }

    /// Whether the point is gone (deleted elsewhere): the server no longer has it, or its thread's list read again no longer holds it.
    /// The page then goes, quietly, as the point's sheet does.
    static func gone(_ held: CheckpointChangesRead.State?, from list: ThreadCheckpointsVisit.List?, checkpoint: String) -> Bool {
        if held == .gone { return true }
        guard case let .listed(points)? = list else { return false }
        return !points.contains { $0.id == checkpoint }
    }

    /// The point's name as Kept lists it, nil until its list is read (the bar holds its line meanwhile).
    private var pointName: String? {
        guard case let .listed(listed)? = points?.list, let point = listed.first(where: { $0.id == checkpoint }) else { return nil }
        return CheckpointRow(point, now: Date(), timeZone: .current).title
    }

    @ViewBuilder
    private func listed(_ since: ChangedSince) -> some View {
        if since.isEmpty {
            PageLine(words: CheckpointWords.nothingChanged).padding(.top, Look.Space.s).accessibilityIdentifier("kept-changes-none")
        } else {
            if !since.files.isEmpty { SectionHead(title: FilesWords.changed, counted: since.counted) }
            ForEach(since.files) { file in
                SinceRow(file: file) { shell?.push(.threadDiff(thread: thread, path: file.path, base: checkpoint)) }
                    .transition(TouchLoader.arrival(arrived))
            }
            if since.partial { PageLine(words: FilesWords.changedCut).accessibilityIdentifier("kept-changes-partial") }
        }
    }

    @ViewBuilder
    private func failed(_ words: String) -> some View {
        PageLine(words: words, error: true).accessibilityIdentifier("kept-changes-failed")
        Button(Said.tryAgain) { changes?.readAgain(checkpoint) }
            .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
            .fixedSize()
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.m)
    }

    /// The list's shape while it is read: its head and a few rows.
    private static let skeleton: [SkeletonRow] = [.subHead, .page(glyph: true), .page(glyph: true), .page(glyph: true), .page(glyph: true), .page(glyph: true)]

    private var loading: some View {
        TouchLoader(Self.skeleton, waitsOn: "Waiting for the server", said: KeptChangesWords.reading) {
            arrived = true
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.l)
    }
}

/// A file changed since the point: its name over the folder holding it, and the mark of how it changed, as Files' Changed draws a
/// changed file; it opens what changed in it since the point, a deleted one too.
private struct SinceRow: View {
    let file: ChangedSince.File
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            PageRow(symbol: .document, title: file.name, detail: file.folder.isEmpty ? nil : file.folder) {
                ChangeMark(mark: file.mark)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([file.name, file.said, file.folder].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("kept-changes-row")
    }
}

/// The words of the page of what changed since a point that the kit's do not say.
enum KeptChangesWords {
    static let reading = "Reading what changed since this point"
}
