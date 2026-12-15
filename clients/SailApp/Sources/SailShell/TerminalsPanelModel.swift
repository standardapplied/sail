import Foundation
import Observation
import SailAPI
import SailChat
import SailDesign
import SailSession

/// Terminals' side panel's rows (DESIGN-SYSTEM.md section 4): this Mac's name and its terminals, fed from their change path
/// (``TerminalsView``), the one shown chosen; then each running Cloud thread computer of the person's and its sessions, read from
/// `GET /v1/terminals` on entering Terminals and again when the stream tells a computer or its terminal sessions changed (a session
/// opened, ended or titled, `terminal.sessions.changed`), never on a timer. A row is renamed
/// in place: one of this Mac's by a name kept on this Mac, a Cloud session by its title on the server, shown at once and taken back,
/// the refusal said, where the server refuses it.
@Observable
@MainActor
package final class TerminalsPanelModel {
    /// A Cloud session's row: its thread and channel, its session, the title its owner gave it (nil for none), the words it is said
    /// by (its title, else what it runs) and whether another client holds it.
    package struct CloudRow: Equatable, Identifiable, Sendable {
        package let thread: String
        package let channel: String
        package let session: String
        package let given: String?
        package let title: String
        package let elsewhere: Bool

        package var id: String {
            "\(thread)/\(session)"
        }
    }

    /// One running Cloud thread computer: its thread, its title, its channel's name where the person's channels hold it, and its
    /// sessions.
    package struct CloudGroup: Equatable, Identifiable, Sendable {
        package let id: String
        package let title: String
        package let channel: String?
        package let rows: [CloudRow]

        /// Its channel as a person reads it, "# app"; nil where it is not known.
        package var channelSaid: String? {
            channel.map { "# \($0)" }
        }

        /// The whole of what it is, for its tooltip and VoiceOver: "# app / Fix the flaky upload test".
        package var said: String {
            channelSaid.map { "\($0) / \(title)" } ?? title
        }
    }

    /// How the Cloud's terminals stand: no one signed in, being read the first time, read, or why the read failed.
    package enum Cloud: Equatable, Sendable {
        case signedOut, loading, listed([CloudGroup]), failed(String)
    }

    /// A rename the server refused: the row, and why, in its words.
    package struct Refused: Equatable, Sendable {
        package let row: String
        package let why: String
    }

    package private(set) var mac = ""
    package private(set) var rows: [LocalTerminals.Row] = []
    /// This Mac's terminal the main surface shows, by its session.
    package private(set) var chosen: String?
    /// How many times the list was given the keys (``takeKeys()``): each time its list takes them.
    package private(set) var keysAsked = 0
    package private(set) var cloud = Cloud.signedOut
    /// The row whose title is being typed over, by its id: a terminal's session, or a Cloud row's ``CloudRow/id``.
    package private(set) var renaming: String?
    package private(set) var refused: Refused?

    /// A terminal's row chosen, and whether by the arrow keys, which leave the keys with the list.
    @ObservationIgnored var onChoose: @MainActor (String, _ byKeys: Bool) -> Void = { _, _ in }
    @ObservationIgnored var onClose: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onNewTerminal: @MainActor () -> Void = {}
    /// One of this Mac's terminals named by the person.
    @ObservationIgnored var onRename: @MainActor (String, String) -> Void = { _, _ in }
    /// A Cloud row chosen: its thread's Terminal opened on it.
    @ObservationIgnored var onOpen: @MainActor (CloudRow) -> Void = { _ in }
    /// The API as the person signed in now, nil while no one is or Sail does not ask the server.
    @ObservationIgnored package var reach: @MainActor () -> SailClient? = { nil }
    /// A channel's name, where the person's channels hold it.
    @ObservationIgnored package var channelName: @MainActor (String) -> String? = { _ in nil }

    /// The last read's computers and the read that answered them; by row, the title sent and not yet answered, and the title the
    /// server answered with the newest read asked when it did, which stands over every read asked before it. One count numbers
    /// every read and rename asked, and the newest rename of each row.
    @ObservationIgnored private var listed: (read: Int, computers: [ThreadTerminals])?
    @ObservationIgnored private var sent: [String: String?] = [:]
    @ObservationIgnored private var answered: [String: (title: String?, read: Int)] = [:]
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var renames: [String: Int] = [:]
    /// The row a run of clicks began on, which its second click renames.
    @ObservationIgnored private var pressed: String?

    /// Terminals entered by the person with no terminal to take them: its list takes the keys.
    package func takeKeys() {
        keysAsked += 1
    }

    package init() {}

    package func show(mac: String, _ rows: [LocalTerminals.Row], chosen: String?) {
        self.mac = mac
        self.rows = rows
        self.chosen = chosen
    }

    /// The Cloud's terminals read again: signed out, none, and said so; the first read says it loads, a later one keeps the rows
    /// until it answers. Only the newest read's answer is taken.
    @discardableResult
    package func refresh() -> Task<Void, Never>? {
        asked += 1
        reads = asked
        guard let client = reach() else {
            (listed, sent, answered, renames, refused, renaming, cloud) = (nil, [:], [:], [:], nil, nil, .signedOut)
            return nil
        }
        if listed == nil { cloud = .loading }
        let read = reads
        return Task { [weak self] in
            let answer: Result<Terminals, SailError>
            do throws(SailError) {
                answer = .success(try await client.send(.terminals))
            } catch {
                answer = .failure(error)
            }
            self?.take(answer, read: read)
        }
    }

    /// What the store told while Terminals shows: a computer changed (one that stops lists no sessions, whose ends no hook may
    /// tell), its terminal sessions, or the connection (signed in or out, or the stream back after a break, which may have missed a
    /// change), read again; the person's channels read, the heads said again.
    @discardableResult
    package func told(_ changed: SessionStore.Changed) -> Task<Void, Never>? {
        if !changed.isDisjoint(with: [.computers, .terminals, .connection]) { return refresh() }
        if changed.contains(.me) { draw() }
        return nil
    }

    private func take(_ answer: Result<Terminals, SailError>, read: Int) {
        guard read == reads else { return }
        switch answer {
        case let .success(terminals):
            listed = (read, terminals.terminals)
            answered = answered.filter { $0.value.read >= read }
            draw()
        case let .failure(error):
            listed = nil
            cloud = ChatWords.refusal(error).map(Cloud.failed) ?? .signedOut
        }
    }

    /// The Cloud's rows as read, each title sent and not yet answered shown in place of the one read; a computer with no session
    /// lists nothing.
    private func draw() {
        guard let listed else { return }
        cloud = .listed(listed.computers.filter { !$0.sessions.isEmpty }.map { computer in
            return CloudGroup(id: computer.threadID, title: ThreadWords.title(computer.title), channel: channelName(computer.channelID), rows: computer.sessions.map { session in
                let id = "\(computer.threadID)/\(session.name)"
                let given = sent.keys.contains(id) ? sent[id] ?? nil : answered[id].map(\.title) ?? session.title
                return CloudRow(
                    thread: computer.threadID, channel: computer.channelID, session: session.name, given: given,
                    title: given ?? ThreadWords.runs(session), elsewhere: session.attached > 0
                )
            })
        })
    }

    /// Whether row `id` is drawn chosen: only the row whose terminal the main surface shows, one of this Mac's. A Cloud session opens
    /// in its thread's Terminal, never in Terminals' main surface, so no Cloud row is ever chosen.
    package func isChosen(_ id: String) -> Bool {
        id == chosen
    }

    /// The Cloud row `id`, as listed now.
    package func cloudRow(_ id: String) -> CloudRow? {
        guard case let .listed(groups) = cloud else { return nil }
        return groups.lazy.flatMap(\.rows).first { $0.id == id }
    }

    /// Row `id` clicked, the `count`th click of a run: the first acts at once, as every single click does (one of this Mac's
    /// chosen, a Cloud session's thread's Terminal opened on it); a double-click renames only the row its first click was on.
    package func clicked(_ id: String, count: Int) {
        if count >= 2 {
            if id == pressed { beginRename(id) }
            return
        }
        if rows.contains(where: { $0.session == id }) {
            pressed = id
            onChoose(id, false)
        } else if let row = cloudRow(id) {
            pressed = id
            onOpen(row)
        }
    }

    /// Row `id`'s title turned into a field holding it: its row's menu, a double-click on it, F2 on the chosen terminal.
    package func beginRename(_ id: String) {
        refused = nil
        renaming = id
    }

    /// Row `id`'s rename ended: `typed` kept by Return or the keys going elsewhere, nil for Escape, which keeps the title. Kept,
    /// the spaces round it are left out and nothing clears the name given. One of this Mac's is named at once; a Cloud session's
    /// title shows at once and is sent, the read's taken back and the refusal said where the server refuses it. A title unchanged
    /// sends nothing.
    @discardableResult
    package func endRename(_ id: String, typed: String?) -> Task<Void, Never>? {
        guard renaming == id else { return nil }
        renaming = nil
        guard let typed else { return nil }
        if rows.contains(where: { $0.session == id }) {
            onRename(id, typed)
            return nil
        }
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String? = trimmed.isEmpty ? nil : trimmed
        guard let row = cloudRow(id), title != row.given, let client = reach() else { return nil }
        sent[id] = .some(title)
        draw()
        asked += 1
        let rename = asked
        renames[id] = rename
        return Task { [weak self] in
            let answer: Result<SessionTitled, SailError>
            do throws(SailError) {
                answer = .success(try await client.send(try .titleSession(row.session, thread: row.thread, title: title)))
            } catch {
                answer = .failure(error)
            }
            self?.renamed(row, answer, rename: rename)
        }
    }

    /// Row `row`'s title answered: the server's taken as the session's over every read asked before now, or, refused, the one read
    /// shown again and why said. A rename the person made after it owns the row.
    private func renamed(_ row: CloudRow, _ answer: Result<SessionTitled, SailError>, rename: Int) {
        guard renames[row.id] == rename else { return }
        sent[row.id] = nil
        switch answer {
        case let .success(titled):
            answered[row.id] = (titled.title, asked)
        case let .failure(error):
            refused = Refused(row: row.id, why: ChatWords.refusal(error) ?? error.description)
        }
        draw()
    }
}

extension LocalTerminals.Row: Identifiable {
    package var id: String {
        session
    }
}
