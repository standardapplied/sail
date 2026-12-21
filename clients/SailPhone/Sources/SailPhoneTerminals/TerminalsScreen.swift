import SailDesign
import SailPanels
import SailPhoneShell
import SailTerminal
import SailTouchLook
import SailTouchTerminal
import SwiftUI

/// The Terminals destination: the person's Cloud terminals by the computer they run on, and the terminal a row opens. A compact width
/// pushes the terminal over the list, a page on the shell's path; a regular width (an iPad, a folded-open phone) keeps the list on
/// the left and the terminal on the right.
struct TerminalsScreen: View {
    let hub: TerminalsHub
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @State private var picking = false
    @State private var launched = false
    /// Whether the terminal shows beside the list (a wide page), as the page's width last said: what a row or a new session does.
    @State private var sideBySide = false

    var body: some View {
        GeometryReader { proxy in
            let beside = sizeClass == .regular && PageSplit.splits(width: proxy.size.width)
            Group {
                if beside {
                    // Each column has its own bar: the list's says "Terminals" at its leading edge with the +, the terminal's (its
                    // own navigation stack) its title and its keyboard button, so nothing straddles the fold.
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            HStack {
                                Text("Terminals")
                                    .sailText(.panelTitle)
                                    .foregroundStyle(Color(look.text))
                                    .accessibilityAddTraits(.isHeader)
                                Spacer(minLength: Look.Space.s)
                                newButton
                            }
                            .padding(.horizontal, Look.Space.l)
                            .frame(minHeight: Look.Size.bar)
                            TerminalList(hub: hub, picking: $picking, shownBeside: true, open: show)
                        }
                        .frame(width: PageSplit.listWidth(page: proxy.size.width))
                        Rectangle().fill(Color(look.separator)).frame(width: Look.hairline).ignoresSafeArea()
                        NavigationStack {
                            if let id = hub.selected {
                                TerminalHost(hub: hub, id: id)
                            } else {
                                BesideEmpty()
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .toolbar(.hidden, for: .navigationBar)
                } else {
                    TerminalList(hub: hub, picking: $picking, shownBeside: false, open: show)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { newButton } }
                }
            }
            .onChange(of: beside, initial: true) { _, now in sideBySide = now }
            .task(id: hub.list.rows.count + 100 * hub.list.computers.count) {
                guard !launched, !hub.list.computers.isEmpty else { return }
                launched = true
                if LaunchTerminals.picker { picking = true }
                if let wanted = LaunchTerminals.opened, let row = hub.list.rows.first(where: { $0.id == wanted || $0.session == wanted }) {
                    show(row.id)
                }
            }
        }
        .background(Color(look.surface).ignoresSafeArea())
        .sheet(isPresented: $picking) {
            NewSessionSheet(computers: hub.list.computers) { thread in
                picking = false
                startSession(in: thread)
            }
        }
        .alert("Can’t start a terminal", isPresented: Binding(get: { hub.creationFailure != nil }, set: { if !$0 { hub.creationFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(hub.creationFailure ?? "")
        }
    }

    /// What a row does: shows its terminal beside the list, or pushes it over the list as a page of the shell's path.
    private func show(_ id: String) {
        if sideBySide { hub.open(id) } else { shell?.push(.terminal(id), on: .terminals) }
    }

    /// A new session, shown once it is started: beside the list as soon as the hub holds it, else as a page over it.
    private func startSession(in thread: String) {
        hub.startSession(in: thread) { id in if !sideBySide { shell?.push(.terminal(id), on: .terminals) } }
    }

    private var newButton: some View {
        Button { newTerminal() } label: {
            if hub.creating != nil { ProgressView() } else { LineIconView(icon: .plus, size: 22) }
        }
        .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
        .disabled(hub.list.computers.isEmpty || hub.creating != nil)
        .tip("New terminal")
        .accessibilityIdentifier("terminals-new")
    }

    /// A new session: in the one computer there is, else the one the person picks.
    private func newTerminal() {
        let computers = hub.list.computers
        if computers.count == 1, let only = computers.first {
            startSession(in: only.id)
        } else if !computers.isEmpty {
            picking = true
        }
    }
}

/// What the launch arguments ask to see at once: the picker for a new terminal (`-terminals-new`), a terminal opened
/// (`-place terminal:ID`, the row's id or its session's name), and the keyboard raised on it (`-terminals-keyboard`).
enum LaunchTerminals {
    static let picker = CommandLine.arguments.contains("-terminals-new")
    static let keyboard = CommandLine.arguments.contains("-terminals-keyboard")
    static let opened: String? = {
        guard let at = CommandLine.arguments.firstIndex(of: "-place"), at + 1 < CommandLine.arguments.count else { return nil }
        let place = CommandLine.arguments[at + 1]
        return place.hasPrefix("terminal:") ? String(place.dropFirst("terminal:".count)) : nil
    }()
}

/// The right-hand side while no terminal is chosen.
private struct BesideEmpty: View {
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            LineIconView(icon: .terminal, size: 32).foregroundStyle(Color(look.textTertiary))
            Text("Choose a terminal")
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.terminal).ignoresSafeArea())
    }
}

/// The list: its states, the rows by computer, a row's swipe, menu and rename.
struct TerminalList: View {
    let hub: TerminalsHub
    @Binding var picking: Bool
    let shownBeside: Bool
    let open: (String) -> Void
    @Environment(\.look) private var look
    @State private var renaming: CloudTerminalsModel.Row?
    @State private var draft = ""
    @State private var closing: CloudTerminalsModel.Row?
    @State private var unclosed: String?

    var body: some View {
        let model = hub.list
        Group {
            switch model.state {
            case .signedOut, .loading: Skeleton()
            case let .failed(why): FailedList(why: why) { model.refresh() }
            case .listed:
                if model.groups.isEmpty {
                    EmptyList(canStart: !model.computers.isEmpty) { picking = true }
                } else {
                    rows(model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.surface))
        .alert("Rename terminal", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $draft)
            Button("Rename") { if let row = renaming { model.rename(row.id, to: draft) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert(closeQuestion, isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            Button("Close", role: .destructive) { if let row = closing { close(row) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The program running in it will end. Leaving the app instead keeps it running.")
        }
        .alert("Terminal still open", isPresented: Binding(get: { unclosed != nil }, set: { if !$0 { unclosed = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(unclosed ?? "")
        }
        .alert("Can’t rename", isPresented: Binding(get: { model.refused != nil }, set: { if !$0 { model.dismissRefusal() } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.refused?.why ?? "")
        }
    }

    /// As the Mac asks it: of the terminal by its name where it has one.
    private var closeQuestion: String {
        guard let row = closing else { return "" }
        return row.given == nil ? "Close this terminal?" : "Close \(row.title)?"
    }

    private func rows(_ model: CloudTerminalsModel) -> some View {
        List {
            ForEach(model.groups) { group in
                Section {
                    ForEach(group.rows) { row in
                        Button { open(row.id) } label: { TerminalRow(row: row) }
                            .buttonStyle(.plain)
                            .listRowBackground(rowBackground(row))
                            .listRowSeparatorTint(Color(look.separator))
                            .opacity(hub.closing.contains(row.id) ? Look.dim : 1)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { askToClose(row) } label: { Label("Close", systemImage: "xmark") }
                                    .tint(Color(look.error))
                            }
                            .contextMenu {
                                Button { draft = row.given ?? ""; renaming = row } label: { Label("Rename", systemImage: "pencil") }
                                Button(role: .destructive) { askToClose(row) } label: { Label("Close", systemImage: "xmark") }
                            }
                    }
                } header: {
                    ComputerHead(group: group)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await model.refresh()?.value }
        .accessibilityIdentifier("terminals-list")
    }

    private func rowBackground(_ row: CloudTerminalsModel.Row) -> Color {
        shownBeside && hub.selected == row.id ? Color(look.fillChosen) : Color(look.surface)
    }

    /// A terminal running a program asks first, as the Mac does; a bare shell closes at once.
    private func askToClose(_ row: CloudTerminalsModel.Row) {
        if row.program.family != .shell || row.wants != nil { closing = row } else { close(row) }
    }

    private func close(_ row: CloudTerminalsModel.Row) {
        Task {
            if case let .unconfirmed(why) = await hub.close(row.id) { unclosed = why }
        }
    }
}

/// The computers a new terminal may be started on, one to choose.
struct NewSessionSheet: View {
    let computers: [CloudTerminalsModel.Group]
    let choose: (String) -> Void
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(computers) { group in
                Button { choose(group.id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title).sailText(.label).foregroundStyle(Color(look.text)).lineLimit(1)
                        if let channel = group.channelSaid {
                            Text(channel).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color(look.surfacePop))
                .accessibilityIdentifier("terminals-computer-" + group.id)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(look.surfacePop))
            .navigationTitle("New terminal on")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .sailLook()
    }
}
