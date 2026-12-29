import SailAPI
import SailDesign
import SailFiles
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTerminalWire
import SailTouchLook
import SwiftUI

/// What changed in one file of a thread's sandbox (``DocumentDiffRead``), pushed from Files' Changed: the file's name over its folder
/// in the bar; how it changed and since when, the base chosen from a quiet menu (the last commit, or a kept point); then each hunk under
/// the lines it spans, its lines in the code face with their numbers before and now: an added line on the quiet fill after a +, a
/// removed one struck through in the secondary ink after a −, a kept one plain. No colour: ink and fills alone. A hunk's lines keep
/// their own line each and scroll sideways together, as code reads, never wrapped mid-token. Open file at the foot opens the reader,
/// for any file not deleted. Lines of the page's shape while it is read; a binary or unchanged file, or one too large to diff, said in
/// words. Shown again (back from the reader), it reads the file again, what it showed standing until the answer; gone, it lets the
/// file's diff go. A long diff is drawn as it scrolls into view, its facts built once an answer.
struct DiffScreen: View {
    private static let kinds: SessionStore.Changed = [.thread, .threads, .connection]

    let session: PhoneSession
    let thread: String
    /// Its path under the workspace.
    let path: String
    let hub: KeptHub
    let files: ThreadFilesHub
    @State private var base: String?
    @State private var diffs: DocumentDiffRead?
    @State private var points: ThreadCheckpointsVisit?
    /// The skeleton of the read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.threadIsOnTop) private var onTop

    init(session: PhoneSession, thread: String, path: String, base: String?, hub: KeptHub, files: ThreadFilesHub) {
        self.session = session
        self.thread = thread
        self.path = path
        self.hub = hub
        self.files = files
        _base = State(initialValue: base)
    }

    var body: some View {
        let _ = session.watch(Self.kinds)
        let held = diffs?.files[path]
        let named = DiffFacts.split(path)
        let drawn = Self.shown(held)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Meta(summary: held?.facts?.summary, reading: drawn == nil, menu: menu)
                switch drawn {
                case let .hunks(hunks)?:
                    ForEach(hunks) { HunkView(hunk: $0) }.transition(TouchLoader.arrival(arrived))
                case let .none(words)?:
                    PageLine(words: words).accessibilityIdentifier("diff-said").transition(TouchLoader.arrival(arrived))
                case let .tooLarge(words)?:
                    PageLine(words: words).accessibilityIdentifier("diff-too-large").transition(TouchLoader.arrival(arrived))
                case nil:
                    failedOrReading(held)
                }
            }
            .padding(.bottom, Look.Space.xxl)
            .easesSteps(on: held?.step)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            if Self.opens(held) { OpenFileFoot { shell?.push(.threadFile(thread: thread, path: Self.absolute(path, under: files.visit(thread).root).key)) } }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .pageHead(named.name, thread: named.folder.isEmpty ? FilesWords.title : named.folder)
        .onAppear {
            let read = diffs ?? hub.diffs(thread)
            diffs = read
            points = points ?? hub.points(thread)
            read.refresh(path, base: base)
        }
        .onChange(of: base) { _, chosen in diffs?.read(path, base: chosen) }
        .onChange(of: onTop, initial: true) { _, top in
            if top, session.store.held(thread: thread) == nil { session.store.open(thread: thread) }
        }
        .onDisappear { hub.leave(thread, diff: path) }
        .accessibilityIdentifier("diff-page")
    }

    /// What the page shows of the file's diff as held, its facts as they were built with the answer: none while it is read or failed.
    static func shown(_ held: DocumentDiffRead.Held?) -> DiffFacts.Body? {
        switch held?.state {
        case .read?: held?.facts?.body
        case let .tooLarge(words)?: .tooLarge(words)
        case .reading?, .failed?, nil: nil
        }
    }

    /// Whether Open file stands at the foot: the diff is read and its file is not deleted, or it was too large to diff.
    static func opens(_ held: DocumentDiffRead.Held?) -> Bool {
        switch held?.state {
        case let .read(diff)?: diff.status != .known(.deleted)
        case .tooLarge?: true
        case .reading?, .failed?, nil: false
        }
    }

    /// `relative` under the sandbox's folder `root` (its files' visit's), as the reader names a file.
    static func absolute(_ relative: String, under root: FileName) -> FileName {
        FileName(root.slashed + Array(relative.utf8))
    }

    @ViewBuilder
    private func failedOrReading(_ held: DocumentDiffRead.Held?) -> some View {
        if case let .failed(words)? = held?.state {
            Group {
                PageLine(words: words, error: true).accessibilityIdentifier("diff-failed")
                Button(Said.tryAgain) { diffs?.readAgain(path) }
                    .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
                    .fixedSize()
                    .padding(.horizontal, Look.Space.xl)
                    .padding(.top, Look.Space.m)
            }
            .transition(TouchLoader.arrival(arrived))
        } else {
            TouchLoader(Array(repeating: .list(level: 0, glyph: false), count: 8), waitsOn: "Waiting for the server", said: DiffWords.reading) { arrived = true }
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.m)
        }
    }

    /// The kept points' names a diff can be against, as their list holds them.
    private var kept: [CheckpointRow] {
        guard case let .listed(listed)? = points?.list else { return [] }
        let list = CheckpointList(listed, showsAll: true, now: Date())
        return list.yours + list.automatic
    }

    private func pointName(_ id: String?) -> String? {
        guard let id else { return nil }
        return kept.first { $0.id == id }?.title
    }

    /// The base's quiet menu: the last commit, then each kept point, the chosen one checked.
    private var menu: some View {
        Menu {
            Picker(DiffWords.since, selection: $base) {
                Text(DiffWords.lastCommit).tag(String?.none)
                ForEach(kept) { point in Text(point.title).tag(String?.some(point.id)) }
            }
        } label: {
            HStack(spacing: Look.Space.xs) {
                Text(pointName(base) ?? DiffWords.lastCommit).sailText(.small.weighted(.medium)).foregroundStyle(Color(look.text)).lineLimit(1)
                Image(systemName: Symbol.chevronDown.rawValue).sailSymbol(.xs, weight: .semibold).foregroundStyle(Color(look.textTertiary))
            }
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(DiffWords.since)
        .accessibilityValue(pointName(base) ?? DiffWords.lastCommit)
        .accessibilityIdentifier("diff-base")
    }
}

/// How the file changed, quiet under the bar: its words, then the base's menu, which a file too large to diff still offers.
private struct Meta<Menu: View>: View {
    let summary: String?
    let reading: Bool
    let menu: Menu
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .center, spacing: Look.Space.xs) {
            Text(DiffWords.lead(summary))
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .lineLimit(2)
                .wordsSkeleton(reading)
                .accessibilityIdentifier("diff-summary")
            menu
        }
        .padding(.horizontal, Look.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One hunk: the lines it spans, quiet in the code face, then its lines, which scroll sideways together, each as wide as the widest
/// and the page at the least, so an added line's fill runs the width. Its widest line is measured once, out of sight, and its lines
/// drawn as they scroll into view.
public struct HunkView: View {
    let hunk: DiffFacts.Hunk
    @State private var page = 0.0
    @State private var widest = 0.0
    @Environment(\.look) private var look

    /// `hunk`, drawn: a knowledge file's change draws its hunks with it too.
    public init(hunk: DiffFacts.Hunk) {
        self.hunk = hunk
    }

    public var body: some View {
        let most = max(page, widest)
        let width: CGFloat? = most > 0 ? CGFloat(most) : nil
        VStack(alignment: .leading, spacing: 0) {
            Text(hunk.head)
                .sailMono(.key)
                .foregroundStyle(Color(look.textTertiary))
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.l)
                .padding(.bottom, Look.Space.xs)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(hunk.lines) { DiffLineView(line: $0, digits: hunk.digits, width: width) }
                }
                .frame(width: width, alignment: .leading)
                .background(alignment: .topLeading) { measure }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onGeometryChange(for: Double.self) { (proxy: GeometryProxy) -> Double in proxy.size.width } action: { (seen: Double) in page = seen }
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("diff-hunk")
    }

    /// The hunk's widest line, drawn out of sight at its own width: the width every line of it takes.
    @ViewBuilder private var measure: some View {
        if let line = hunk.widest {
            DiffLineView(line: line, digits: hunk.digits, width: nil)
                .fixedSize()
                .hidden()
                .accessibilityHidden(true)
                .onGeometryChange(for: Double.self) { (proxy: GeometryProxy) -> Double in proxy.size.width } action: { (seen: Double) in widest = seen }
        }
    }
}

/// One line of a hunk: its numbers before and now, its mark, its words; an added line on the quiet fill, a removed one struck
/// through in the secondary ink. Read to VoiceOver as what happened to it and its words.
private struct DiffLineView: View {
    let line: DiffFacts.Line
    let digits: Int
    /// The width it takes, its hunk's; nil, its own (as it is measured).
    let width: CGFloat?
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
            number(line.old)
            number(line.new)
            Text(Self.mark(line.kind))
                .sailMono(.code.weighted(.semibold))
                .foregroundStyle(Color(line.kind == .added ? look.text : look.textTertiary))
            Text(line.text.isEmpty ? " " : line.text)
                .sailMono(.code)
                .strikethrough(line.kind == .deleted, color: Color(look.textTertiary))
                .foregroundStyle(Color(line.kind == .deleted ? look.textSecondary : look.text))
                .fixedSize()
        }
        .padding(.horizontal, Look.Space.l)
        .frame(width: width, alignment: .leading)
        .background(line.kind == .added ? Color(look.fillWell) : Color.clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.said)
    }

    /// A line number, right-aligned in the hunk's widest number's room; blank where the line is not on that side.
    private func number(_ value: Int?) -> some View {
        let shown = value.map(String.init) ?? ""
        let padded = String(repeating: " ", count: max(0, digits - shown.count)) + shown
        return Text(padded).sailMono(.code).foregroundStyle(Color(look.textTertiary))
    }

    static func mark(_ kind: DiffFacts.Kind) -> String {
        switch kind {
        case .added: "+"
        case .deleted: "−"
        case .kept, .other: " "
        }
    }
}

/// Open file, at the page's foot over its ground.
private struct OpenFileFoot: View {
    let press: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: press) { Text(DiffWords.openFile).frame(maxWidth: .infinity) }
            .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
            .padding(.horizontal, Look.Space.xl)
            .padding(.vertical, Look.Space.s)
            .frame(maxWidth: .infinity)
            .background(Color(look.ground))
            .accessibilityIdentifier("diff-open-file")
    }
}

enum DiffWords {
    static let reading = "Reading what changed", since = "since", lastCommit = "Last commit", openFile = CheckpointWords.openFile

    /// The summary without the base's own name, which the menu says after it: "Modified · 4 added · 2 removed · since".
    static func lead(_ summary: String?) -> String {
        guard let summary else { return since }
        var parts = summary.components(separatedBy: " · ")
        parts.removeLast()
        parts.append(since)
        return parts.joined(separator: " · ")
    }
}
