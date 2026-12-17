import Foundation
import SailAPI
import SailTerminal

/// This Mac's terminals as the Terminals place lists them: each a session of this Mac's terminal host the app opened (a `mac-`
/// name), in the order they were opened, and the one chosen. A value: the place's view holds one and draws it. What is kept of it
/// between launches is ``Kept``: its order, where each opened, what its program last called it and the name the person gave it, and
/// the one chosen; a relaunch
/// lists the host and brings back each kept terminal the host still runs, in its place, then every other `mac-` session it runs.
package struct LocalTerminals: Equatable, Sendable {
    /// One terminal: its session, the folder it opened in, what its program last called it (OSC 0 or 2, "" for nothing), the name
    /// the person gave it (nil for none), the folder its shell last reported (OSC 7, as sent, "" for none), and how its session ended
    /// where it did.
    package struct Terminal: Equatable, Codable, Sendable {
        package let session: String
        package let folder: String
        package var title = ""
        package var name: String?
        package var reported = ""
        package var ended: String?

        package init(session: String, folder: String, title: String = "", name: String? = nil, reported: String = "", ended: String? = nil) {
            self.session = session
            self.folder = folder
            self.title = title
            self.name = name
            self.reported = reported
            self.ended = ended
        }

        enum CodingKeys: String, CodingKey {
            case session, folder, title, name, reported
        }
    }

    /// What is kept between launches: the terminals in their order, how each ended left out, and the one chosen.
    package struct Kept: Equatable, Codable, Sendable {
        package let terminals: [Terminal]
        package let chosen: String?
    }

    /// A row of the side panel's list: its session, its title (numbered where another row has the same), and under it where it
    /// is and, once its session ended, how.
    package struct Row: Equatable, Sendable {
        package let session: String
        package let title: String
        package let detail: String
        /// Its program ended, and the row stays saying how.
        package let ended: Bool
        /// What its one line says at its end (DESIGN-SYSTEM.md section 6, Terminals): Ended, else its folder's last part as `~/name`,
        /// nothing for the home.
        package let mark: String

        package init(session: String, title: String, detail: String, ended: Bool = false, mark: String = "") {
            self.session = session
            self.title = title
            self.detail = detail
            self.ended = ended
            self.mark = mark
        }
    }

    package private(set) var terminals: [Terminal] = []
    package private(set) var chosen: String?

    package init() {}

    /// What a listing of the host that names `live` sessions brings back of `kept`: each kept terminal it still runs, in its kept
    /// order, then each other `mac-` session it runs, opened in `home`; the kept choice where it came back, else the first.
    package static func restored(_ kept: Kept?, live: [String], home: String) -> LocalTerminals {
        var made = LocalTerminals()
        let running = Set(live)
        made.terminals = (kept?.terminals ?? []).filter { running.contains($0.session) }
        let held = Set(made.terminals.map(\.session))
        made.terminals += live.filter { $0.hasPrefix(Place.thisMacSessions) && !held.contains($0) }.map { Terminal(session: $0, folder: home) }
        made.chosen = kept?.chosen.flatMap { chosen in held.contains(chosen) ? chosen : nil } ?? made.terminals.first?.session
        return made
    }

    /// What is kept of it between launches.
    package var kept: Kept {
        Kept(terminals: terminals, chosen: chosen)
    }

    /// The terminal chosen.
    package var shown: Terminal? {
        chosen.flatMap(terminal(_:))
    }

    package func terminal(_ session: String) -> Terminal? {
        terminals.first { $0.session == session }
    }

    /// A new terminal of session `session`, opened in `folder`, last in the list, and chosen.
    package mutating func open(_ session: String, in folder: String) {
        terminals.append(Terminal(session: session, folder: folder))
        chosen = session
    }

    /// Terminal `session` chosen, where it is listed.
    package mutating func choose(_ session: String) {
        guard terminal(session) != nil else { return }
        chosen = session
    }

    /// The terminal `step` rows from the one chosen, wrapping round: Show Next and Show Previous Terminal.
    package mutating func step(_ step: Int) {
        guard !terminals.isEmpty else { return }
        let at = terminals.firstIndex { $0.session == chosen } ?? 0
        chosen = terminals[((at + step) % terminals.count + terminals.count) % terminals.count].session
    }

    /// Terminal `session` taken out of the list; while it was chosen, the one after it is, else the one before (``TerminalChoice``).
    package mutating func close(_ session: String) {
        let before = terminals.map(\.session)
        guard before.contains(session) else { return }
        terminals.removeAll { $0.session == session }
        guard chosen == session else { return }
        chosen = TerminalChoice.after(closing: session, in: before)
    }

    /// Its program called terminal `session` `title`.
    package mutating func title(_ title: String, of session: String) {
        change(session) { $0.title = title }
    }

    /// The person named terminal `session` `name`, which stands over its program's title until cleared: a name of nothing but
    /// spaces clears it.
    package mutating func rename(_ session: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        change(session) { $0.name = trimmed.isEmpty ? nil : trimmed }
    }

    /// Its shell reported its folder as `reported`.
    package mutating func report(_ reported: String, of session: String) {
        change(session) { $0.reported = reported }
    }

    /// Its session ended, said so ("Ended 11:02 · exit 3"); nil, it runs again (a host of another version made to serve, and the
    /// session opened again).
    package mutating func ended(_ said: String?, of session: String) {
        change(session) { $0.ended = said }
    }

    private mutating func change(_ session: String, _ change: (inout Terminal) -> Void) {
        guard let at = terminals.firstIndex(where: { $0.session == session }) else { return }
        change(&terminals[at])
    }

    /// The folder `terminal` is in on this Mac: the one its shell last reported where that is a folder here (`isFolder`), else the
    /// one it opened in.
    package static func folder(of terminal: Terminal, hostNames: Set<String>, isFolder: (String) -> Bool) -> String {
        ReportedFolder.path(terminal.reported, hostNames: hostNames).flatMap { isFolder($0) ? $0 : nil } ?? terminal.folder
    }

    /// Where a new terminal opens: in the chosen one's folder, else `home`.
    package func folderForNew(home: String, hostNames: Set<String>, isFolder: (String) -> Bool) -> String {
        shown.map { Self.folder(of: $0, hostNames: hostNames, isFolder: isFolder) } ?? home
    }

    /// The rows the side panel lists, in order: each titled by the name the person gave it, as given; else by its program, else by
    /// its folder's name ("Home" for the person's home), numbered after the first of the same title ("Home 2"); under it what
    /// informs: its folder as a path, the home written `~` at its start, none where it is the home, and how it ended where it did.
    package func rows(home: String, hostNames: Set<String>, isFolder: (String) -> Bool) -> [Row] {
        var seen: [String: Int] = [:]
        return terminals.map { terminal in
            let folder = Self.folder(of: terminal, hostNames: hostNames, isFolder: isFolder)
            let detail = [Self.said(folder, home: home), terminal.ended].compactMap(\.self).joined(separator: " · ")
            let ended = terminal.ended != nil
            let mark = ended ? TerminalsWords.ended : Self.said(folder, home: home) ?? ""
            if let name = terminal.name { return Row(session: terminal.session, title: name, detail: detail, ended: ended, mark: mark) }
            let named = terminal.title.isEmpty ? Self.name(of: folder, home: home) : terminal.title
            let count = (seen[named] ?? 0) + 1
            seen[named] = count
            return Row(session: terminal.session, title: count > 1 ? "\(named) \(count)" : named, detail: detail, ended: ended, mark: mark)
        }
    }

    /// A folder's name as a terminal's title: the home's "Home", else its last part.
    static func name(of folder: String, home: String) -> String {
        folder == home ? LocalWords.home : URL(filePath: folder).lastPathComponent
    }

    /// A folder as a row and the header say it (``LocalPlaces/shown(_:home:)``): `~` only for a folder truly under the home, the
    /// real path otherwise; nothing for the home itself, which its title already says.
    package static func said(_ folder: String, home: String) -> String? {
        folder == home ? nil : LocalPlaces.shown(folder, home: home)
    }
}

/// Which terminal Terminals shows once the one it shows closes (its program exited, or the person closed it): the one after it in
/// `rows`, the side panel's order (this Mac's, then the Cloud's), else the one before it, else none, for the place's empty state.
/// One not in `rows` (a new Cloud session not listed yet) gives way to the first row.
package enum TerminalChoice {
    package static func after(closing closed: String, in rows: [String]) -> String? {
        guard let at = rows.firstIndex(of: closed) else { return rows.first }
        if rows.indices.contains(at + 1) { return rows[at + 1] }
        return at > 0 ? rows[at - 1] : nil
    }
}
