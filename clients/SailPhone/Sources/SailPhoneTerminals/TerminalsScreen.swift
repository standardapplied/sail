import SailDesign
import SailPanels
import SailPhoneShell
import SailTerminal
import SailTouchLook
import SailTouchTerminal
import SwiftUI

/// The Terminals destination: the person's Cloud terminals by the sandbox they run on. A row opens its terminal as a page of the
/// Terminals tab's path on the shell, which draws it beside the list where the page is wide and over it where it is narrow; the
/// list says which row is open and chooses another.
struct TerminalsScreen: View {
    let hub: TerminalsHub
    var launch = TerminalsLaunch()
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @State private var picking = false
    @State private var launched = false

    var body: some View {
        TerminalList(hub: hub, picking: $picking, open: show)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { newButton } }
            .background(Color(look.ground).ignoresSafeArea())
            .task(id: hub.list.rows.count + 100 * hub.list.computers.count) {
                guard !launched, !hub.list.computers.isEmpty else { return }
                launched = true
                if launch.picker { picking = true }
                if let wanted = launch.opened, let row = hub.list.rows.first(where: { $0.id == wanted || $0.session == wanted }) {
                    show(row.id)
                }
            }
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

    /// What a row does: its terminal is the first page of the tab's path.
    private func show(_ id: String) {
        shell?.show(.terminal(id), on: .terminals)
    }

    /// A new session, shown once it is started.
    private func startSession(in thread: String) {
        hub.startSession(in: thread) { id in shell?.show(.terminal(id), on: .terminals) }
    }

    private var newButton: some View {
        Button { newTerminal() } label: {
            if hub.creating != nil { TouchBusyMark(instead: .plus, side: TouchIcon.barLine) } else { LineIconView(icon: .plus, size: TouchIcon.barLine) }
        }
        .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
        .disabled(hub.list.computers.isEmpty || hub.creating != nil)
        .tip("New terminal")
        .accessibilityIdentifier("terminals-new")
    }

    /// A new session: in the one sandbox there is, else the one the person picks.
    private func newTerminal() {
        let computers = hub.list.computers
        if computers.count == 1, let only = computers.first {
            startSession(in: only.id)
        } else if !computers.isEmpty {
            picking = true
        }
    }
}

/// What the one who composes the app asks the Terminals to open with. The app itself asks nothing.
public struct TerminalsLaunch: Equatable, Sendable {
    /// The picker for a new terminal is up once the sandboxes are read.
    public var picker: Bool
    /// A terminal is opened once the list has it, by its row's id or its session's name.
    public var opened: String?
    /// A terminal's screen opens with the keyboard up.
    public var keyboard: Bool

    public init(picker: Bool = false, opened: String? = nil, keyboard: Bool = false) {
        self.picker = picker
        self.opened = opened
        self.keyboard = keyboard
    }
}

/// The list: its states, the rows by sandbox, a row's swipe, menu and rename.
struct TerminalList: View {
    let hub: TerminalsHub
    @Binding var picking: Bool
    let open: (String) -> Void
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.listHasPageBeside) private var beside
    @State private var renaming: CloudTerminalsModel.Row?
    @State private var draft = ""
    @State private var closing: CloudTerminalsModel.Row?
    @State private var unclosed: String?
    /// The skeleton of its read showed, so what takes its place fades in.
    @State private var arrived = false

    var body: some View {
        let model = hub.list
        Group {
            switch model.state {
            case .signedOut, .loading: TerminalsLoading { arrived = true }
            case let .failed(why): FailedList(why: why) { model.refresh() }.transition(TouchLoader.arrival(arrived))
            case .listed:
                if model.groups.isEmpty {
                    EmptyList(canStart: !model.computers.isEmpty) { picking = true }.transition(TouchLoader.arrival(arrived))
                } else {
                    rows(model).transition(TouchLoader.arrival(arrived))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.ground))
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
                            .buttonStyle(.row(rest: chosen(row) ? .chosen : .bare, id: "terminal-row-" + row.session))
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color(look.ground))
                            .listRowSeparator(.hidden)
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
                    SandboxHead(group: group).listRowInsets(EdgeInsets())
                }
                .listSectionSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .refreshable { await model.refresh()?.value }
        .accessibilityIdentifier("terminals-list")
    }

    /// Whether `row` is the terminal shown beside the list.
    private func chosen(_ row: CloudTerminalsModel.Row) -> Bool {
        beside && shell?.path(of: .terminals).first == .terminal(row.id)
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

/// The sandboxes a new terminal may be started on, one to choose.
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
                    .padding(.horizontal, PickList.inset)
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .pickButton(on: look.surfacePop)
                .accessibilityIdentifier("terminals-sandbox-" + group.id)
            }
            .pickList(on: look.surfacePop)
            .barTitle("New terminal on")
            .toolbar { SheetClose("Cancel") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .sailLook()
    }
}
