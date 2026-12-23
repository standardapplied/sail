import SailAPI
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The list of the Inbox: its tabs, then what the chosen list shows: skeleton rows while it is read, its rows under their heads, one
/// line and a button where it is empty or could not be read.
struct InboxList: View {
    let feed: InboxFeed
    @Environment(\.look) private var look
    @State private var snoozing: InboxRowLook?

    private var panel: InboxPanelModel { feed.panel }

    var body: some View {
        VStack(spacing: 0) {
            InboxTabs(chosen: panel.tab) { feed.choose($0) }
            content
        }
        .sensoryFeedback(.success, trigger: feed.acted)
        .sensoryFeedback(.error, trigger: refused) { old, new in new > old }
    }

    private var refused: Int {
        panel.rows.filter { if case .refused? = $0.outcome { true } else { false } }.count
    }

    @ViewBuilder private var content: some View {
        switch panel.shows {
        case .reading:
            SkeletonRows()
        case .empty:
            Quiet(title: panel.tab.empty.title, words: panel.tab.empty.body)
        case let .failed(error):
            Quiet(title: InboxWords.failed, words: nil, action: error.mayTryAgain ? Said.tryAgain : nil) { panel.tryAgain() }
        case let .items(_, more, failed):
            rows(more: more, failed: failed)
        }
    }

    private func rows(more: Bool, failed: SailError?) -> some View {
        List {
            ForEach(Array(panel.sections.enumerated()), id: \.offset) { _, section in
                let look = InboxSectionLook(section, more: more)
                Section {
                    ForEach(look.rows, id: \.id) { row in line(row) }
                } header: {
                    if let head = look.head { Head(words: head) }
                }
                .listSectionSeparator(.hidden)
            }
            if let failed {
                Foot(words: InboxWords.readFailed, action: failed.mayTryAgain ? Said.tryAgain : nil) { panel.tryAgain() }
            } else if more {
                Foot(words: nil, action: InboxWords.showMore) { panel.more() }
                    .onAppear { panel.more() }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 44)
        .refreshable { await feed.refresh() }
        .confirmationDialog(InboxWords.snooze, isPresented: Binding(get: { snoozing != nil }, set: { if !$0 { snoozing = nil } }), presenting: snoozing) { row in
            ForEach(row.swipe.snoozes, id: \.id) { way in Button(way.title) { run(way, on: row.id) } }
        }
        .sheet(item: Binding(get: { feed.editing }, set: { feed.editing = $0 })) { editing in
            EditFirstSheet(question: editing.question, draft: editing.draft, why: editing.why) { words in feed.send(edited: words, from: editing) }
        }
    }

    private func settle(_ does: InboxAskAction.Does, on id: String) {
        guard let facts = panel.rows.first(where: { $0.id == id }) else { return }
        feed.act(does, on: facts)
    }

    private func line(_ row: InboxRowLook) -> some View {
        InboxRow(row: row, selected: panel.chosen == row.id, act: { run($0, on: row.id) }, answer: { feed.answer($0, on: row.id) }, settle: { settle($0, on: row.id) }, resolve: { note in
            switch note {
            case .refused: panel.discard(row.id)
            case .unconfirmed: panel.again(row.id)
            }
        })
        .onTapGesture { if !row.pending { feed.open(row.id) } }
        .accessibilityAddTraits(.isButton)
        .swipeActions(edge: .trailing, allowsFullSwipe: row.swipe.firm != nil) {
            if let firm = row.swipe.firm {
                Button { run(firm, on: row.id) } label: { Label(firm.title, systemImage: firm == .reopen ? "arrow.uturn.backward" : "checkmark") }
                    .tint(Color(look.inverse))
            }
            if !row.swipe.snoozes.isEmpty {
                Button { snoozing = row } label: { Label(InboxWords.snooze, systemImage: "clock") }
                    .tint(Color(look.textTertiary))
            }
        }
        .contextMenu {
            ForEach(row.acts, id: \.id) { one in Button(one.title) { run(one, on: row.id) } }
        }
        .accessibilityActions {
            if let ask = row.ask, ask.open {
                ForEach(ask.main + ask.more) { one in Button(one.title) { settle(one.does, on: row.id) } }
            }
            ForEach(row.answers) { one in Button(one.title) { feed.answer(one, on: row.id) } }
            ForEach(row.acts, id: \.id) { one in Button(one.title) { run(one, on: row.id) } }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Color(look.separator))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .accessibilityIdentifier("inbox.row.\(row.id)")
    }

    private func run(_ act: InboxAct, on id: String) {
        guard let facts = panel.rows.first(where: { $0.id == id }) else { return }
        feed.act(act, on: facts)
    }
}

/// A section's head: quiet, over its rows.
private struct Head: View {
    let words: String
    @Environment(\.look) private var look

    var body: some View {
        Text(words)
            .sailText(.label)
            .foregroundStyle(Color(look.textSecondary))
            .textCase(nil)
            .padding(.horizontal, Look.Space.l)
            .padding(.top, Look.Space.s)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(Color(look.surface))
            .listRowInsets(EdgeInsets())
            .accessibilityAddTraits(.isHeader)
    }
}

/// The line at the list's end: that a later read failed, with Try again, or Show more.
private struct Foot: View {
    let words: String?
    let action: String?
    let perform: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.xs) {
            if let words { Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)) }
            if let action {
                Button(action: perform) { Text(action).sailText(.label).frame(minHeight: 44) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("inbox.foot")
            }
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// A list that holds nothing, or could not be read: its title, what it says, and what to do about it.
private struct Quiet: View {
    let title: String
    let words: String?
    var action: String?
    var perform: () -> Void = {}
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.s) {
            Text(title).sailTitle(.title).foregroundStyle(Color(look.text)).multilineTextAlignment(.center)
            if let words { Text(words).sailText(.body).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center) }
            if let action {
                Button(action: perform) {
                    Text(action).sailText(.labelStrong).padding(.horizontal, Look.Space.l).frame(minHeight: 44)
                }
                .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
                .buttonStyle(.plain)
                .padding(.top, Look.Space.s)
                .accessibilityIdentifier("inbox.tryAgain")
            }
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: Look.readableWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// What stands in the rows' place while the list is read: four rows' shapes, breathing, still under Reduce Motion.
private struct SkeletonRows: View {
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0 ..< 4, id: \.self) { index in
                HStack(alignment: .top, spacing: Look.Space.m) {
                    Circle().frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: Look.Space.s) {
                        Capsule().frame(width: 120 + Double(index % 2) * 60, height: 12)
                        Capsule().frame(maxWidth: 220 - Double(index) * 16, minHeight: 10, maxHeight: 10)
                    }
                    Spacer()
                    Capsule().frame(width: 34, height: 10)
                }
                .foregroundStyle(Color(look.fillWellStrong))
                .padding(.horizontal, Look.Space.l)
                .padding(.vertical, Look.Space.l)
                .overlay(alignment: .bottom) { Rectangle().fill(Color(look.separator)).frame(height: Look.hairline) }
            }
            Spacer(minLength: 0)
        }
        .opacity(dim ? Look.dim : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PanelWords.loading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
        .onAppear { dim = true }
    }
}
