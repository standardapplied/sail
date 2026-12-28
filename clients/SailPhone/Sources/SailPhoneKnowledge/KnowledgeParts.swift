import SailAPI
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// A knowledge page's head in the bar, beside Back: its title, with the small chevron of a menu where the title opens one, over a quiet
/// line (whose knowledge, or who changed the file and when), each one line, the second's room held from the first frame. A header to
/// VoiceOver; where it opens the menu, a button anywhere in it.
struct KnowledgeHead: ToolbarContent {
    let title: String
    let detail: String?
    var menu: (() -> Void)?

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if let menu {
                Button(action: menu) { KnowledgeHeadWords(title: title, detail: detail, opens: true) }
                    .buttonStyle(KnowledgeHeadPress())
                    .accessibilityLabel(title)
                    .accessibilityValue(detail ?? "")
                    .accessibilityHint("Shows whose knowledge to show")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("knowledge-title")
            } else {
                KnowledgeHeadWords(title: title, detail: detail, opens: false)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

private struct KnowledgeHeadWords: View {
    let title: String
    let detail: String?
    let opens: Bool
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.xs) {
                BarTitle(title)
                if opens {
                    Image(systemName: Symbol.chevronDown.rawValue)
                        .sailSymbol(.xs, weight: .semibold)
                        .foregroundStyle(Color(look.textSecondary))
                }
            }
            Text(detail ?? " ")
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The head pressed: dimmed while held, as the bar's items are.
private struct KnowledgeHeadPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? Look.dim : 1)
    }
}

/// A comma- or tab-separated file as a table, the page's own scroll in both directions: its header line on the quiet fill over its rows,
/// no rules between them, each column as wide as its widest cell of the first rows (within bounds), figures set to the trailing edge;
/// the rows drawn as they scroll into view and the whole moving sideways as one where it is wider than the page. A cell is one line,
/// cut at its end. `foot` stands under the rows (the next window's Show more).
struct KnowledgeTableView<Foot: View>: View {
    let rows: [[String]]
    let anchor: UnitPoint
    @ViewBuilder let foot: () -> Foot
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var unit = 8.0

    /// How many rows are measured for the columns' widths and kinds.
    static var measured: Int { 60 }

    var body: some View {
        let widths = columns
        let numbers = numeric(widths.count)
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: Look.Space.xs / 2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, cells in
                    row(cells, widths: widths, numbers: numbers, head: index == 0)
                }
                foot()
            }
            .padding(.horizontal, Look.Space.l)
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
        .defaultScrollAnchor(anchor)
        .accessibilityIdentifier("knowledge-table")
    }

    private func row(_ cells: [String], widths: [Double], numbers: [Bool], head: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(widths.enumerated()), id: \.offset) { column, width in
                Text(column < cells.count ? cells[column] : "")
                    .sailText(head ? .small.weighted(.semibold) : .small)
                    .foregroundStyle(Color(head ? look.textSecondary : look.text))
                    .lineLimit(1)
                    .monospacedDigit()
                    .padding(.horizontal, Look.Space.s)
                    .frame(width: width, alignment: numbers[column] ? .trailing : .leading)
            }
        }
        .frame(minHeight: Look.Size.controlRegular)
        .background(head ? Color(look.fillWell) : Color.clear, in: RoundedRectangle(cornerRadius: Look.Corner.control, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Which columns hold numbers alone in the rows measured, under their header: set to the trailing edge, as figures read.
    private func numeric(_ count: Int) -> [Bool] {
        let sample = rows.dropFirst().prefix(Self.measured)
        return (0 ..< count).map { (column: Int) -> Bool in
            let cells = sample.compactMap { (cells: [String]) -> String? in column < cells.count && !cells[column].isEmpty ? cells[column] : nil }
            return !cells.isEmpty && cells.allSatisfy { Double($0.replacingOccurrences(of: ",", with: "")) != nil }
        }
    }

    /// Each column's width: its widest cell of the first rows, in characters, at the body's scale, between bounds.
    private var columns: [Double] {
        let sample = rows.prefix(Self.measured)
        let count = sample.map(\.count).max() ?? 0
        return (0 ..< count).map { (column: Int) -> Double in
            let widest = sample.map { (cells: [String]) -> Int in column < cells.count ? cells[column].count : 0 }.max() ?? 0
            let room = Double(widest) * unit + Look.Space.s * 2
            return min(max(room, unit * 8), unit * 32)
        }
    }
}

/// A file's lines in the code face, a row each, drawn as they scroll into view; selectable.
struct KnowledgeTextView: View {
    let lines: [String]
    @Environment(\.look) private var look

    var body: some View {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            Text(line.isEmpty ? " " : line)
                .sailMono(.code)
                .foregroundStyle(Color(look.text))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Look.Space.xl)
        }
    }
}

/// A new file's name, asked on a fitted sheet: the field, focused, what it makes or why it cannot under it, and Create, the primary,
/// disabled until a name is typed. Created, the editor of the new file opens.
struct KnowledgeNameSheet: View {
    let prefix: String
    let admin: Bool
    let create: (String) -> Void
    @State private var typed: String
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    private let pressesCreate: Bool

    init(prefix: String, admin: Bool, typed: String = "", creates: Bool = false, create: @escaping (String) -> Void) {
        self.prefix = prefix
        self.admin = admin
        self.create = create
        _typed = State(initialValue: typed)
        pressesCreate = creates
    }

    var body: some View {
        let checked = KnowledgeName.check(typed, under: prefix, admin: admin)
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(KnowledgeWords.nameTitle).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
            TextField(KnowledgeWords.namePrompt, text: $typed)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .onSubmit { press(checked) }
                .padding(.horizontal, Look.Space.m)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .accessibilityLabel(KnowledgeWords.name)
                .accessibilityIdentifier("knowledge-name")
            note(checked)
            Button { press(checked) } label: { Text(KnowledgeWords.create).frame(maxWidth: .infinity) }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(Self.path(checked) == nil)
                .accessibilityIdentifier("knowledge-create")
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .easesSteps(on: checked)
        .fittedSheet(first: 240)
        .onAppear {
            focused = true
            if pressesCreate { press(checked) }
        }
    }

    @ViewBuilder private func note(_ checked: KnowledgeName.Checked) -> some View {
        switch checked {
        case let .refused(words):
            Text(words).sailText(.small).foregroundStyle(Color(look.error)).accessibilityIdentifier("knowledge-name-refused")
        case .empty, .path:
            Text(KnowledgeWords.nameNote).sailText(.small).foregroundStyle(Color(look.textSecondary))
        }
    }

    private func press(_ checked: KnowledgeName.Checked) {
        guard let path = Self.path(checked) else { return }
        create(path)
    }

    static func path(_ checked: KnowledgeName.Checked) -> String? {
        if case let .path(path) = checked { path } else { nil }
    }
}

/// Someone else's write, told where a write of the person's was refused for its revision: what is said, where the file is now where
/// `saysWhere` (a rename's, which goes from there), See their change where it changed the file's words (what they changed since the
/// revision the person was shown), and any other way on beside it, on the quiet fill.
struct KnowledgeNoticeView<Beside: View>: View {
    let notice: KnowledgeNotice
    var saysWhere = false
    let see: () -> Void
    let beside: (() -> Beside)?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(notice.words).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            if saysWhere, let now = notice.now {
                Text(KnowledgeWords.now(now))
                    .sailText(.small.weighted(.medium))
                    .foregroundStyle(Color(look.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("knowledge-conflict-where")
            }
            if notice.changesWords || beside != nil {
                HStack(spacing: Look.Space.l) {
                    if notice.changesWords {
                        Button(KnowledgeWords.seeTheirChange, action: see)
                            .sailText(.small.weighted(.semibold))
                            .foregroundStyle(Color(look.text))
                            .accessibilityIdentifier("knowledge-see-their-change")
                    }
                    beside?()
                }
                .buttonStyle(.plain)
                .frame(minHeight: Look.Size.controlRegular)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Look.Space.m)
        .padding(.top, Look.Space.m)
        .padding(.bottom, notice.changesWords || beside != nil ? Look.Space.xs : Look.Space.m)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("knowledge-conflict")
    }
}

extension KnowledgeNoticeView {
    init(notice: KnowledgeNotice, see: @escaping () -> Void, @ViewBuilder beside: @escaping () -> Beside) {
        self.init(notice: notice, see: see, beside: Optional(beside))
    }
}

extension KnowledgeNoticeView where Beside == EmptyView {
    init(notice: KnowledgeNotice, saysWhere: Bool = false, see: @escaping () -> Void) {
        self.init(notice: notice, saysWhere: saysWhere, see: see, beside: nil)
    }
}

/// A page with nothing to show but what is said of it: a title, a line, and one way on where there is one.
struct KnowledgeLack: View {
    let title: String
    let words: String?
    var action: String?
    var perform: () -> Void = {}
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            Text(title).sailTitle(.heading).foregroundStyle(Color(look.text)).multilineTextAlignment(.center)
            if let words {
                Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
            }
            if let action {
                Button(action: perform) { Text(action) }
                    .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                    .fixedSize()
                    .padding(.top, Look.Space.xs)
                    .accessibilityIdentifier("knowledge-lack-action")
            }
        }
        .padding(.horizontal, Look.Space.xxl)
        .padding(.top, Look.Space.xxl * 3)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// The foot of a list or a file with more to read: a quiet Show more, busy in place while the next is read; where it failed, what
/// the server said and Try again.
struct KnowledgeMoreFoot: View {
    let reaching: Bool
    let failure: String?
    /// Its inset from the side of what holds it: a page's words', or a table cell's.
    var inset = Look.Space.xl
    let more: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            if let failure {
                Text(KnowledgeWords.moreUnread + " " + failure)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("knowledge-more-failed")
            }
            Button(action: more) {
                HStack(spacing: BusyLabel.spinnerGap) {
                    if reaching { ProgressView().controlSize(.mini) }
                    Text(reaching ? KnowledgeWords.reading : failure == nil ? KnowledgeWords.showMore : Said.tryAgain)
                }
                    .sailText(.label)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(minHeight: Look.Size.bar)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(reaching)
            .accessibilityIdentifier("knowledge-more")
        }
        .padding(.horizontal, inset)
        .padding(.top, Look.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
