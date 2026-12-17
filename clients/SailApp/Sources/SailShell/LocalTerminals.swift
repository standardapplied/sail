import Foundation
import SailAPI
import SailDesign
import SailTerminal

/// This Mac's terminals as the Terminals place lists them: each a session of this Mac's terminal host the app opened (a `mac-`
/// name), in the order they were opened, and the one chosen. A value: the place's view holds one and draws it. What is kept of it
/// between launches is ``Kept``: its order, where each opened, what its program last called it and the name the person gave it, and
/// the one chosen, and its splits (``SplitViews``); a relaunch lists the host and brings back each kept terminal the host still runs,
/// in its place, then every other `mac-` session it runs, and each split of those it still runs. The terminal chosen is always its
/// split's focused one, so the list's choice, the header, ⌘1 to ⌘9 and the Files beside it keep one meaning.
package struct LocalTerminals: Equatable, Sendable {
    /// One terminal: its session, the folder it opened in, what its program last called it (OSC 0 or 2, "" for nothing), the name
    /// the person gave it (nil for none), the folder its shell last reported (OSC 7, as sent, "" for none), how its session ended
    /// where it did, and what runs in it, which is live and never kept.
    package struct Terminal: Equatable, Codable, Sendable {
        package let session: String
        package let folder: String
        package var title = ""
        package var name: String?
        package var reported = ""
        package var ended: String?
        package var running = RunningProgram()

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

    /// What is kept between launches: the terminals in their order, how each ended left out, the one chosen, and the splits, nil
    /// for none (a value kept before splits came back reads so).
    package struct Kept: Equatable, Codable, Sendable {
        package let terminals: [Terminal]
        package let chosen: String?
        package var splits: [SplitView.Kept]?

        package init(terminals: [Terminal], chosen: String?, splits: [SplitView.Kept]? = nil) {
            self.terminals = terminals
            self.chosen = chosen
            self.splits = splits
        }
    }

    /// A row of the side panel's list: its session, its title (numbered where another row has the same), under it where it is
    /// and, once its session ended, how; and what runs in it.
    package struct Row: Equatable, Sendable {
        package let session: String
        package let title: String
        package let detail: String
        /// Its program ended, and the row stays saying how.
        package let ended: Bool
        /// What its one line says at its end (DESIGN-SYSTEM.md section 6, Terminals): Ended, else its folder as `~/a/b`, nothing for
        /// the home.
        package let mark: String
        /// The program its glyph shows (``RunningProgram/mark``).
        package let program: ProgramMark

        package init(session: String, title: String, detail: String, ended: Bool = false, mark: String = "", program: ProgramMark = .shell) {
            self.session = session
            self.title = title
            self.detail = detail
            self.ended = ended
            self.mark = mark
            self.program = program
        }
    }

    package private(set) var terminals: [Terminal] = []
    package private(set) var chosen: String?
    /// The terminals split side by side.
    package private(set) var splits = SplitViews()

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
        made.splits = SplitViews.restored(kept?.splits ?? [], live: made.terminals.map(\.session))
        if let chosen = made.chosen { made.splits.focus(chosen) }
        return made
    }

    /// What is kept of it between launches: each terminal less what is live (how it ended, what runs in it), so a change of those
    /// alone writes nothing.
    package var kept: Kept {
        let kept = terminals.map { Terminal(session: $0.session, folder: $0.folder, title: $0.title, name: $0.name, reported: $0.reported) }
        return Kept(terminals: kept, chosen: chosen, splits: splits.isEmpty ? nil : splits.kept)
    }

    /// The split the chosen terminal is in, nil where it shows alone.
    package var shownSplit: SplitView? {
        chosen.flatMap(splits.view(holding:))
    }

    /// The sessions in the list's order: each split's together (``SplitViews/ordered(_:)``).
    package var order: [String] {
        splits.ordered(terminals.map(\.session))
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

    /// Terminal `session` chosen, where it is listed: in a split, its split shows with it focused.
    package mutating func choose(_ session: String) {
        guard terminal(session) != nil else { return }
        chosen = session
        splits.focus(session)
    }

    /// The chosen terminal's half split off along `axis` for a new terminal of session `session`, opened in `folder`, last in the
    /// terminals' order and listed beside its split, chosen and focused; false, nothing changed, where no terminal is chosen or a
    /// half would be under `minimum` in `size` (``SplitViews/split(_:_:adding:in:minimum:scale:)``).
    package mutating func split(_ axis: SplitLayout.Axis, opening session: String, in folder: String, size: SplitLayout.Size, minimum: SplitLayout.Size, scale: Double) -> Bool {
        guard let chosen, terminal(session) == nil, splits.split(chosen, axis, adding: session, in: size, minimum: minimum, scale: scale) else { return false }
        open(session, in: folder)
        return true
    }

    /// `body` done to the chosen terminal's split, the terminal it then focuses chosen: a move of focus, a divider, equal shares,
    /// zoom, a smaller room. Nothing where the chosen terminal is in none.
    package mutating func changeSplit(_ body: (inout SplitView) -> Void) {
        guard let shown = chosen else { return }
        var focused = shown
        splits.change(shown) { view in
            body(&view)
            focused = view.focused
        }
        chosen = focused
    }

    /// The terminal `step` rows from the one chosen in the list's order, wrapping round: Show Next and Show Previous Terminal.
    package mutating func step(_ step: Int) {
        let order = order
        guard !order.isEmpty else { return }
        let at = order.firstIndex { $0 == chosen } ?? 0
        choose(order[((at + step) % order.count + order.count) % order.count])
    }

    /// Which terminal shows once `session` goes from the shown place, `rows` the side panel's order (this Mac's, then the Cloud's):
    /// in a split, the one its split focuses after (the most recently focused of the rest, ``SplitView/afterClosing(_:)``); else
    /// ``TerminalChoice``'s.
    package func next(afterClosing session: String, in rows: [String]) -> String? {
        splits.view(holding: session)?.afterClosing(session) ?? TerminalChoice.after(closing: session, in: rows)
    }

    /// Terminal `session` taken out of the list and its split, its sibling taking its room; while it was chosen, the terminal
    /// ``next(afterClosing:in:)`` names is.
    package mutating func close(_ session: String) {
        let before = order
        guard before.contains(session) else { return }
        let next = chosen == session ? next(afterClosing: session, in: before) : chosen
        terminals.removeAll { $0.session == session }
        splits.close(session)
        chosen = next
        if let next { splits.focus(next) }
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

    /// The system read what runs in front of terminal `session`: its arguments, nil while its shell is.
    package mutating func read(_ arguments: [String]?, of session: String) {
        change(session) { $0.running.read(arguments) }
    }

    /// A program running in terminal `session` named itself `app`, or is done with its name (nil).
    package mutating func announce(_ app: String?, of session: String) {
        change(session) { $0.running.announce(app) }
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
        return order.compactMap(terminal(_:)).map { terminal in
            let folder = Self.folder(of: terminal, hostNames: hostNames, isFolder: isFolder)
            let detail = [Self.said(folder, home: home), terminal.ended].compactMap(\.self).joined(separator: " · ")
            let ended = terminal.ended != nil
            let mark = ended ? TerminalsWords.ended : Self.said(folder, home: home) ?? ""
            let program = terminal.running.mark
            if let name = terminal.name { return Row(session: terminal.session, title: name, detail: detail, ended: ended, mark: mark, program: program) }
            let named = terminal.title.isEmpty ? Self.name(of: folder, home: home) : terminal.title
            let count = (seen[named] ?? 0) + 1
            seen[named] = count
            return Row(session: terminal.session, title: count > 1 ? "\(named) \(count)" : named, detail: detail, ended: ended, mark: mark, program: program)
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
