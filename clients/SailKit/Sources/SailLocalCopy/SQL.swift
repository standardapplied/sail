#if HAS_SQLITE
/// Every statement the store runs, here and nowhere else.
enum SQL {
    static let schema = [
        """
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID
        """,
        """
        CREATE TABLE channels (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, agents_paused INTEGER NOT NULL, unread INTEGER NOT NULL,
            position INTEGER NOT NULL, cursor INTEGER NOT NULL, opened_at REAL NOT NULL DEFAULT 0,
            members_held INTEGER NOT NULL DEFAULT 0, members_cursor INTEGER NOT NULL DEFAULT 0,
            unread_cursor INTEGER NOT NULL DEFAULT 0, read_cursor INTEGER NOT NULL DEFAULT 0, read_through INTEGER NOT NULL DEFAULT -1, lists_after INTEGER NOT NULL DEFAULT 0, since INTEGER NOT NULL DEFAULT 0,
            threads_held INTEGER NOT NULL DEFAULT 0, threads_cursor INTEGER NOT NULL DEFAULT 0,
            threads_next TEXT, floor_rank INTEGER, floor_at REAL, floor_id TEXT
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE members (
            channel_id TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL, name TEXT NOT NULL, left INTEGER NOT NULL,
            for_person TEXT, harness TEXT, cursor INTEGER NOT NULL, PRIMARY KEY (channel_id, id)
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE threads (
            id TEXT PRIMARY KEY, channel_id TEXT NOT NULL, client_id TEXT, title TEXT NOT NULL, visibility TEXT NOT NULL,
            owner TEXT NOT NULL, participants TEXT NOT NULL, last_seq INTEGER NOT NULL, last_author TEXT NOT NULL,
            last_text TEXT NOT NULL, last_at REAL NOT NULL, last_read_seq INTEGER NOT NULL, computer_kind TEXT NOT NULL,
            computer_state TEXT NOT NULL, template_version TEXT, created_at REAL NOT NULL, cursor INTEGER NOT NULL, agent TEXT, turn TEXT,
            last_cursor INTEGER NOT NULL, line_cursor INTEGER NOT NULL, rank INTEGER NOT NULL, read_known INTEGER NOT NULL, heard_cursor INTEGER NOT NULL DEFAULT 0, read_cursor INTEGER NOT NULL DEFAULT 0, lo INTEGER, hi INTEGER, held_cursor INTEGER, opened_at REAL NOT NULL DEFAULT 0
        ) WITHOUT ROWID
        """,
        "CREATE INDEX threads_by_activity ON threads (channel_id, rank DESC, last_at DESC, id DESC)",
        """
        CREATE TABLE messages (
            thread_id TEXT NOT NULL, seq INTEGER NOT NULL, id TEXT NOT NULL, client_id TEXT, author TEXT NOT NULL,
            at REAL NOT NULL, kind TEXT NOT NULL, text TEXT, cursor INTEGER NOT NULL, mentions TEXT, turn_id TEXT, steps TEXT,
            clipped INTEGER, ask TEXT, answer TEXT, event INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (thread_id, seq)
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE owed (
            kind TEXT NOT NULL, id TEXT NOT NULL, seq INTEGER NOT NULL, PRIMARY KEY (kind, id)
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE outbox (
            client_id TEXT NOT NULL UNIQUE, thread_id TEXT NOT NULL, text TEXT NOT NULL, delivery TEXT NOT NULL,
            at REAL NOT NULL, failure TEXT
        )
        """,
        "CREATE INDEX outbox_by_thread ON outbox (thread_id)",
        """
        CREATE TABLE heard (
            thread_id TEXT PRIMARY KEY, cursor INTEGER NOT NULL, seq INTEGER NOT NULL DEFAULT 0, author TEXT NOT NULL DEFAULT '',
            text TEXT, at REAL NOT NULL DEFAULT 0, added_cursor INTEGER NOT NULL DEFAULT 0,
            line_cursor INTEGER NOT NULL DEFAULT 0, read_through INTEGER NOT NULL DEFAULT 0, channel_id TEXT NOT NULL DEFAULT ''
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE wanted (
            thread_id TEXT PRIMARY KEY, channel_id TEXT NOT NULL, cursor INTEGER NOT NULL
        ) WITHOUT ROWID
        """,
        """
        CREATE TABLE gone (
            kind TEXT NOT NULL, id TEXT NOT NULL, scope TEXT NOT NULL, cursor INTEGER NOT NULL, PRIMARY KEY (kind, id)
        ) WITHOUT ROWID
        """,
    ]

    static let tables = ["outbox", "owed", "messages", "threads", "members", "channels", "meta", "gone", "heard", "wanted"]

    static let format = "PRAGMA user_version"
    static let connection = ["PRAGMA journal_mode = WAL", "PRAGMA synchronous = NORMAL"]
    static let beforeTables = "PRAGMA auto_vacuum = INCREMENTAL"

    static func stamp(_ format: Int) -> String {
        "PRAGMA user_version = \(format)"
    }

    static let reclaim = ["PRAGMA incremental_vacuum", "PRAGMA wal_checkpoint(TRUNCATE)"]

    static let used = """
        SELECT (page_count - freelist_count) * page_size FROM pragma_page_count, pragma_freelist_count, pragma_page_size
        """

    static let allMeta = "SELECT key, value FROM meta"
    static let getMeta = "SELECT value FROM meta WHERE key = ?1"
    static let setMeta = "INSERT INTO meta (key, value) VALUES (?1, ?2) ON CONFLICT (key) DO UPDATE SET value = excluded.value"

    static let channelColumns = "id, name, agents_paused, unread, cursor"
    static let channels = "SELECT \(channelColumns) FROM channels ORDER BY position"
    static let channel = "SELECT \(channelColumns) FROM channels WHERE id = ?1"
    static let absentChannels = "SELECT id FROM channels WHERE cursor <= ?2 AND id NOT IN (SELECT value FROM json_each(?1))"
    static let putChannel = """
        INSERT INTO channels (id, name, agents_paused, unread, position, cursor, unread_cursor, read_cursor, since)
        VALUES (?1, ?2, ?3, CASE WHEN ?6 > \(readHeard) THEN ?4 ELSE 0 END, ?5, ?6, CASE WHEN ?7 THEN ?6 ELSE 0 END, \(readHeard), ?6)
        ON CONFLICT (id) DO UPDATE SET
            name = \(newer("name", "channels")), agents_paused = \(newer("agents_paused", "channels")),
            unread = CASE WHEN ?7 AND ?6 > channels.unread_cursor THEN excluded.unread ELSE channels.unread END,
            unread_cursor = CASE WHEN ?7 THEN MAX(channels.unread_cursor, ?6) ELSE channels.unread_cursor END,
            position = \(newer("position", "channels")), cursor = MAX(channels.cursor, excluded.cursor)
        """

    /// The cursor of the newest read of the channel heard while it was not held.
    static let readHeard = "COALESCE((SELECT cursor FROM gone WHERE kind = '\(Gone.channelRead.rawValue)' AND id = ?1), 0)"

    /// The column from the incoming row when its cursor is newer than the held row's: at a tie the
    /// first said wins, and a read made while the stream is replayed has the events at or below its
    /// cursor behind it.
    static func newer(_ column: String, _ table: String) -> String {
        "CASE WHEN excluded.cursor > \(table).cursor THEN excluded.\(column) ELSE \(table).\(column) END"
    }
    static let channelUnread = "UPDATE channels SET unread = 1, unread_cursor = ?2 WHERE id = ?1 AND ?2 > unread_cursor AND ?2 > read_cursor"
    static let setUnread = "UPDATE channels SET unread = ?2, unread_cursor = ?3 WHERE id = ?1 AND ?3 >= unread_cursor"
    static let nextPosition = "SELECT COALESCE(MAX(position) + 1, 0) FROM channels"
    static let channelPosition = "SELECT position FROM channels WHERE id = ?1"
    static let openChannel = "UPDATE channels SET opened_at = MAX(opened_at, ?2) WHERE id = ?1"
    static let readChannel = """
        UPDATE channels SET unread = CASE WHEN ?2 + ?3 > unread_cursor THEN 0 ELSE unread END,
            unread_cursor = MAX(unread_cursor, ?2), read_cursor = MAX(read_cursor, ?2),
            read_through = CASE WHEN ?3 = 1 THEN MAX(read_through, ?2) ELSE read_through END WHERE id = ?1
        """
    static let readChannelThreads = """
        UPDATE threads SET last_read_seq = MAX(last_read_seq, last_seq), read_known = 1 WHERE channel_id = ?1 AND last_cursor < ?2 + ?3
        """

    static let channelLists = """
        SELECT threads_held, threads_cursor, threads_next, floor_at, floor_id, floor_rank, lists_after FROM channels WHERE id = ?1
        """
    static let setThreadList = """
        UPDATE channels SET threads_held = 1, threads_cursor = ?2, threads_next = ?3, floor_at = ?4, floor_id = ?5, floor_rank = ?6 WHERE id = ?1
        """
    static let forgetThreadList = """
        UPDATE channels SET threads_held = 0, threads_cursor = 0, threads_next = NULL, floor_at = NULL, floor_id = NULL, floor_rank = NULL,
            lists_after = MAX(lists_after, ?2)
        WHERE id = ?1
        """
    /// What of a channel's list of threads is known, forgotten: that of the channel, or of every channel when it is not named.
    static let forgetThreadLists = """
        UPDATE channels SET threads_held = 0, threads_cursor = 0, threads_next = NULL, floor_at = NULL, floor_id = NULL, floor_rank = NULL,
            lists_after = MAX(lists_after, ?2)
        WHERE ?1 IS NULL OR id = ?1
        """
    /// How new the threads of a channel about to be let go are: an older read of them is out of date, and
    /// cannot make the list of the channel known again.
    static let letGoThrough = """
        SELECT MAX(COALESCE((SELECT MAX(MAX(cursor, last_cursor, line_cursor, read_cursor)) FROM threads
                WHERE channel_id = ?1 AND id NOT IN (SELECT value FROM json_each(?2)) AND id NOT IN (SELECT thread_id FROM outbox)), 0),
            COALESCE((SELECT threads_cursor FROM channels WHERE id = ?1), 0))
        """
    static let forgetMembers = "UPDATE channels SET members_held = 0, members_cursor = 0 WHERE id = ?1"
    static let setMembers = "UPDATE channels SET members_held = 1, members_cursor = MAX(members_cursor, ?2) WHERE id = ?1"
    static let membersHeld = "SELECT members_held, members_cursor FROM channels WHERE id = ?1"

    static let memberColumns = "channel_id, id, kind, name, left, for_person, harness, cursor"
    static let members = "SELECT \(memberColumns) FROM members WHERE channel_id = ?1 ORDER BY name, id"
    static let putMember = """
        INSERT INTO members (channel_id, id, kind, name, left, for_person, harness, cursor) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT (channel_id, id) DO UPDATE SET kind = \(newer("kind", "members")), name = \(newer("name", "members")),
            left = \(newer("left", "members")), for_person = \(newer("for_person", "members")),
            harness = \(newer("harness", "members")), cursor = MAX(members.cursor, excluded.cursor)
        """
    static let absentMembers = "DELETE FROM members WHERE channel_id = ?1 AND cursor <= ?2 AND id NOT IN (SELECT value FROM json_each(?3))"
    static let raiseMembers = "UPDATE channels SET members_cursor = MAX(members_cursor, ?2) WHERE id = ?1 AND members_held = 1"
    static let clearMembers = "DELETE FROM members WHERE channel_id = ?1"

    static let threadColumns = """
        id, channel_id, client_id, title, visibility, owner, participants, last_seq, last_author, last_text, last_at,
        last_read_seq, computer_kind, computer_state, template_version, created_at, cursor, agent, turn
        """
    static let thread = "SELECT \(threadColumns), rank, read_known FROM threads WHERE id = ?1"
    static let threadsOfChannel = """
        SELECT \(threadColumns), rank, read_known FROM threads WHERE channel_id = ?1 AND (rank, last_at, id) >= (?5, ?2, ?3)
        ORDER BY rank DESC, last_at DESC, id DESC LIMIT ?4
        """
    static let threadFields = ["channel_id", "client_id", "title", "visibility", "owner", "participants", "computer_kind", "computer_state", "template_version", "created_at", "agent", "turn"]
    /// Whether a `last` true at cursor `?` is at or before the read of its channel.
    static func readThrough(_ cursor: String, channel: String) -> String {
        """
        (\(cursor) < MAX(COALESCE((SELECT read_cursor FROM channels WHERE id = \(channel)), 0),
            COALESCE((SELECT cursor FROM gone WHERE kind = '\(Gone.channelRead.rawValue)' AND id = \(channel)), 0))
            OR \(cursor) <= COALESCE((SELECT read_through FROM channels WHERE id = \(channel)), -1))
        """
    }

    /// The incoming `last` is the thread's: a later message, or the same one said at a later cursor.
    static let lastWins = "excluded.last_seq > threads.last_seq OR (excluded.last_seq = threads.last_seq AND excluded.line_cursor > threads.line_cursor)"

    static let putThread = """
        INSERT INTO threads (\(threadColumns), last_cursor, line_cursor, rank, read_known, read_cursor)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11,
            MAX(?12, CASE WHEN \(readThrough("?22", channel: "?2")) THEN ?8 ELSE 0 END),
            ?13, ?14, ?15, ?16, ?17, ?20, ?21, ?22, ?22, ?18, ?19, CASE WHEN ?19 THEN ?17 ELSE 0 END)
        ON CONFLICT (id) DO UPDATE SET \(threadFields.map { "\($0) = \(newer($0, "threads"))" }.joined(separator: ", ")),
            last_author = CASE WHEN \(lastWins) THEN excluded.last_author ELSE threads.last_author END,
            last_text = CASE WHEN \(lastWins) THEN excluded.last_text ELSE threads.last_text END,
            last_at = CASE WHEN \(lastWins) THEN excluded.last_at ELSE threads.last_at END,
            line_cursor = CASE WHEN \(lastWins) THEN excluded.line_cursor ELSE threads.line_cursor END,
            last_cursor = CASE WHEN excluded.last_seq > threads.last_seq THEN excluded.last_cursor
                WHEN excluded.last_seq = threads.last_seq THEN MAX(threads.last_cursor, excluded.last_cursor) ELSE threads.last_cursor END,
            last_seq = MAX(threads.last_seq, excluded.last_seq),
            last_read_seq = MAX(threads.last_read_seq, excluded.last_read_seq,
                CASE WHEN \(readThrough("excluded.last_cursor", channel: "excluded.channel_id")) THEN excluded.last_seq ELSE 0 END),
            read_known = MAX(threads.read_known, excluded.read_known),
            read_cursor = CASE WHEN excluded.read_known = 1 THEN MAX(threads.read_cursor, excluded.cursor) ELSE threads.read_cursor END,
            rank = MAX(threads.rank, excluded.rank), cursor = MAX(threads.cursor, excluded.cursor)
        """
    /// The incoming message is the thread's newest line: a later one, or the same said at a later cursor.
    static let lineWins = "?2 > last_seq OR (?2 = last_seq AND ?7 > line_cursor)"

    /// A message of the thread: its line if it is the newest (`line_cursor` is the cursor of the words),
    /// the cursor its `seq` was reached at (`last_cursor`: a change of the words does not move it, `?9`),
    /// the thread's activity raised to the event when the message was added (whether or not a later read
    /// came first), the person's read of it when they wrote it, and what a channel read already says.
    static let advanceLast = """
        UPDATE threads SET
            last_author = CASE WHEN \(lineWins) THEN ?3 ELSE last_author END,
            last_text = CASE WHEN \(lineWins) THEN COALESCE(?4, last_text) ELSE last_text END,
            last_at = CASE WHEN \(lineWins) THEN ?5 ELSE last_at END,
            line_cursor = CASE WHEN \(lineWins) THEN ?7 ELSE line_cursor END,
            last_cursor = CASE WHEN ?2 > last_seq THEN ?7 WHEN ?2 = last_seq AND ?9 THEN MAX(last_cursor, ?7) ELSE last_cursor END,
            last_seq = MAX(last_seq, ?2),
            rank = CASE WHEN ?8 THEN MAX(rank, ?7) ELSE rank END,
            last_read_seq = CASE WHEN ?6 OR \(readThrough("?7", channel: "threads.channel_id")) THEN MAX(last_read_seq, ?2) ELSE last_read_seq END,
            read_known = CASE WHEN ?6 THEN 1 ELSE read_known END
        WHERE id = ?1
        """
    static let readThread = "UPDATE threads SET last_read_seq = MAX(last_read_seq, ?2), read_known = 1, read_cursor = MAX(read_cursor, ?3) WHERE id = ?1"
    static let readKnown = "SELECT read_known FROM threads WHERE id = ?1"
    static let openThread = "UPDATE threads SET opened_at = MAX(opened_at, ?2) WHERE id = ?1"
    static let threadChannel = "SELECT channel_id, cursor FROM threads WHERE id = ?1"
    static let staleThreads = """
        SELECT id FROM threads WHERE channel_id = ?1 AND (rank, last_at, id) >= (?6, ?2, ?3) AND cursor <= ?5 AND last_cursor <= ?5 AND line_cursor <= ?5 AND id NOT IN (SELECT value FROM json_each(?4))
        """
    static let absentThreads = "SELECT id FROM threads WHERE channel_id = ?1 AND cursor <= ?3 AND last_cursor <= ?3 AND line_cursor <= ?3 AND id NOT IN (SELECT value FROM json_each(?2))"

    static let heldRange = "SELECT lo, hi, held_cursor, heard_cursor, cursor FROM threads WHERE id = ?1"
    static let hearMessage = "UPDATE threads SET heard_cursor = MAX(heard_cursor, ?2) WHERE id = ?1"
    static let setRange = "UPDATE threads SET lo = ?2, hi = ?3, held_cursor = ?4 WHERE id = ?1"
    static let clearRange = "UPDATE threads SET lo = NULL, hi = NULL, held_cursor = NULL WHERE id = ?1"
    static let heldThreads = "SELECT id, opened_at, hi - lo + 1 FROM threads WHERE lo IS NOT NULL"
    static let openedChannels = "SELECT id, opened_at FROM channels WHERE threads_held = 1"

    static let messageColumns = "id, client_id, thread_id, seq, author, at, kind, text, cursor, mentions, turn_id, steps, clipped, ask, answer, event"
    static let newestMessages = """
        SELECT \(messageColumns) FROM messages WHERE thread_id = ?1 AND seq < ?2 ORDER BY seq DESC LIMIT ?3
        """
    static let putMessage = """
        INSERT INTO messages (\(messageColumns)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)
        ON CONFLICT (thread_id, seq) DO UPDATE SET id = excluded.id, client_id = excluded.client_id, author = excluded.author,
            at = excluded.at, kind = excluded.kind, text = excluded.text, cursor = excluded.cursor, mentions = excluded.mentions, turn_id = excluded.turn_id, steps = excluded.steps,
            clipped = excluded.clipped, ask = excluded.ask, answer = excluded.answer, event = excluded.event
        WHERE excluded.cursor > messages.cursor
        """
    static let clearMessages = "DELETE FROM messages WHERE thread_id = ?1"
    static let trimMessages = "DELETE FROM messages WHERE thread_id = ?1 AND seq < ?2"
    static let messagesExcept = """
        DELETE FROM messages WHERE thread_id IN (SELECT id FROM threads WHERE channel_id = ?1 AND id NOT IN (SELECT value FROM json_each(?2))
            AND id NOT IN (SELECT thread_id FROM outbox))
        """
    static let threadsInChannel = "SELECT id FROM threads WHERE channel_id = ?1"
    static let dropThread = "DELETE FROM threads WHERE id = ?1"
    static let dropThreadsExcept = """
        DELETE FROM threads WHERE channel_id = ?1 AND id NOT IN (SELECT value FROM json_each(?2)) AND id NOT IN (SELECT thread_id FROM outbox)
        """
    static let dropChannel = "DELETE FROM channels WHERE id = ?1"

    static let send = "INSERT INTO outbox (client_id, thread_id, text, delivery, at) VALUES (?1, ?2, ?3, ?4, ?5)"
    static let pending = "SELECT client_id, thread_id, text, delivery, at, failure FROM outbox WHERE thread_id = ?1 ORDER BY rowid"
    static let owe = "INSERT INTO owed (kind, id, seq) VALUES (?1, ?2, ?3) ON CONFLICT (kind, id) DO UPDATE SET seq = MAX(owed.seq, excluded.seq)"
    static let turnThreads = "SELECT id FROM threads WHERE turn IS NOT NULL ORDER BY id"
    static let owedAmount = "SELECT seq FROM owed WHERE kind = ?1 AND id = ?2"
    static let owedAll = "SELECT kind, id, seq FROM owed ORDER BY kind, id"
    static let settle = "DELETE FROM owed WHERE kind = ?1 AND id = ?2 AND seq <= ?3"
    static let forgetOwedThread = "DELETE FROM owed WHERE kind = 'thread' AND id = ?1"
    static let forgetOwedChannel = "DELETE FROM owed WHERE kind = 'channel' AND id = ?1 OR (kind = 'thread' AND id IN (SELECT id FROM threads WHERE channel_id = ?1))"
    static let unsent = "SELECT client_id, thread_id, text, delivery, at, failure FROM outbox WHERE failure IS NULL ORDER BY rowid"
    static let fail = "UPDATE outbox SET failure = ?2 WHERE client_id = ?1"
    static let failInThread = "UPDATE outbox SET failure = ?2 WHERE thread_id = ?1 AND failure IS NULL"
    static let failInChannel = """
        UPDATE outbox SET failure = ?2 WHERE failure IS NULL AND thread_id IN (SELECT id FROM threads WHERE channel_id = ?1)
        """
    static let retry = "UPDATE outbox SET failure = NULL WHERE client_id = ?1 AND failure IS NOT NULL"
    static let discard = "DELETE FROM outbox WHERE client_id = ?1"
    static let confirm = "DELETE FROM outbox WHERE client_id = ?1 AND thread_id = ?2"

    static let earliest = """
        SELECT MIN(cursor) FROM (
            SELECT CAST(value AS INTEGER) AS cursor FROM meta WHERE key = 'cursor'
            UNION ALL SELECT MIN(MAX(cursor, COALESCE((SELECT cursor FROM gone WHERE kind = '\(Gone.channelReset.rawValue)' AND id = channels.id), 0))) FROM channels
            UNION ALL SELECT MIN(members_cursor) FROM channels WHERE members_held = 1
            UNION ALL SELECT MIN(threads_cursor) FROM channels WHERE threads_held = 1
            UNION ALL SELECT MIN(cursor) FROM threads
            UNION ALL SELECT MIN(held_cursor) FROM threads WHERE lo IS NOT NULL
        )
        """
    static let wipe = tables.filter { $0 != "meta" && $0 != "outbox" && $0 != "owed" }.map { "DELETE FROM \($0)" } + ["DELETE FROM meta WHERE key = 'cursor'"]
    static let wipeAll = tables.map { "DELETE FROM \($0)" }

    static let putGone = """
        INSERT INTO gone (kind, id, scope, cursor) VALUES (?1, ?2, ?3, ?4)
        ON CONFLICT (kind, id) DO UPDATE SET cursor = MAX(gone.cursor, excluded.cursor)
        """
    static let pruneCut = "SELECT cursor FROM gone WHERE kind IN (SELECT value FROM json_each(?1)) ORDER BY cursor DESC LIMIT 1 OFFSET ?2"
    static let pruneGone = "DELETE FROM gone WHERE kind IN (SELECT value FROM json_each(?1)) AND cursor <= ?2"
    static let clearGoneIn = "DELETE FROM gone WHERE kind = '\(Gone.thread.rawValue)' AND scope = ?1"

    /// What says a read at `cursor` is out of date: a removal at or after it, a reset after it, or
    /// a removal forgotten at or after it of a thing not held, or of a channel that came back after the read.
    static func refusedClause(thread: String, channel: String, cursor: String) -> String {
        """
        (kind = '\(Gone.thread.rawValue)' AND id = \(thread) AND cursor >= \(cursor))
            OR (kind = '\(Gone.channel.rawValue)' AND id = \(channel) AND cursor >= \(cursor))
            OR (kind = '\(Gone.threadReset.rawValue)' AND id = \(thread) AND cursor > \(cursor))
            OR (kind = '\(Gone.channelReset.rawValue)' AND id = \(channel) AND cursor > \(cursor))
            OR (kind = '\(Gone.everything.rawValue)' AND cursor > \(cursor))
            OR (kind = '\(Gone.threadsForgotten.rawValue)' AND (id = '' OR id = \(channel)) AND cursor > \(cursor) AND \(thread) IS NOT NULL AND NOT EXISTS (SELECT 1 FROM threads WHERE id = \(thread)))
            OR (kind = '\(Gone.channelsForgotten.rawValue)' AND cursor > \(cursor) AND \(channel) IS NOT NULL AND NOT EXISTS (SELECT 1 FROM channels WHERE id = \(channel) AND since <= \(cursor)))
        """
    }

    static let refused = "SELECT 1 FROM gone WHERE \(refusedClause(thread: "?1", channel: "?2", cursor: "?3")) LIMIT 1"
    static let allOutbox = "SELECT client_id, thread_id, text, delivery, at, failure FROM outbox ORDER BY rowid"
    static let carryOutbox = """
        INSERT OR IGNORE INTO outbox (client_id, thread_id, text, delivery, at, failure) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        """

    static let hear = """
        INSERT INTO heard (thread_id, cursor, seq, author, text, at, added_cursor, line_cursor, channel_id)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, CASE WHEN ?7 THEN ?2 ELSE 0 END, ?2, ?8)
        ON CONFLICT (thread_id) DO UPDATE SET
            author = CASE WHEN \(heardLine) THEN excluded.author ELSE heard.author END,
            text = CASE WHEN \(heardLine) THEN COALESCE(excluded.text, heard.text) ELSE heard.text END,
            at = CASE WHEN \(heardLine) THEN excluded.at ELSE heard.at END,
            line_cursor = CASE WHEN \(heardLine) THEN excluded.line_cursor ELSE heard.line_cursor END,
            channel_id = CASE WHEN excluded.channel_id <> '' THEN excluded.channel_id ELSE heard.channel_id END,
            seq = MAX(heard.seq, excluded.seq), added_cursor = MAX(heard.added_cursor, excluded.added_cursor), cursor = MAX(heard.cursor, excluded.cursor)
        """
    static let heardLine = "excluded.seq > heard.seq OR (excluded.seq = heard.seq AND excluded.line_cursor > heard.line_cursor)"
    static let hearRead = """
        INSERT INTO heard (thread_id, cursor, read_through) VALUES (?1, ?2, ?3)
        ON CONFLICT (thread_id) DO UPDATE SET read_through = MAX(heard.read_through, excluded.read_through), cursor = MAX(heard.cursor, excluded.cursor)
        """
    static let heardAbove = "SELECT 1 FROM heard WHERE channel_id = ?1 AND added_cursor > ?2 LIMIT 1"
    static let heardChannelsThrough = "SELECT DISTINCT channel_id FROM heard WHERE cursor <= ?1 AND channel_id <> '' AND added_cursor > 0"
    static let forgetHeardThread = "DELETE FROM heard WHERE thread_id = ?1"
    static let pruneHeardCut = "SELECT cursor FROM heard ORDER BY cursor DESC LIMIT 1 OFFSET ?1"
    static let pruneHeard = "DELETE FROM heard WHERE cursor <= ?1"
    /// What was heard of a thread while it was not held, laid on the row that has come, each fact at
    /// its own cursor: the newest line (the words by `line_cursor`), the cursor its `seq` was reached
    /// at and the activity of the message that moved it (`added_cursor`, the newest `message.added`
    /// heard: a change of the words or a read does not move either), and what the person read of it.
    static let applyHeard = """
        UPDATE threads SET
            last_author = CASE WHEN \(heardWins) THEN heard.author ELSE threads.last_author END,
            last_text = CASE WHEN \(heardWins) THEN COALESCE(heard.text, threads.last_text) ELSE threads.last_text END,
            last_at = CASE WHEN \(heardWins) THEN heard.at ELSE threads.last_at END,
            line_cursor = CASE WHEN \(heardWins) THEN heard.line_cursor ELSE threads.line_cursor END,
            last_cursor = CASE WHEN heard.seq > threads.last_seq THEN CASE WHEN heard.added_cursor > 0 THEN heard.added_cursor ELSE heard.line_cursor END
                WHEN heard.seq = threads.last_seq AND heard.seq > 0 THEN MAX(threads.last_cursor, heard.added_cursor) ELSE threads.last_cursor END,
            last_seq = MAX(threads.last_seq, heard.seq),
            rank = CASE WHEN heard.added_cursor > 0 THEN MAX(threads.rank, heard.added_cursor) ELSE threads.rank END,
            last_read_seq = MIN(MAX(threads.last_seq, heard.seq),
                MAX(threads.last_read_seq, heard.read_through, CASE WHEN heard.author = ?1 THEN heard.seq ELSE 0 END,
                CASE WHEN heard.seq > 0 AND \(readThrough(heardReach, channel: "threads.channel_id")) THEN heard.seq ELSE 0 END)),
            heard_cursor = MAX(threads.heard_cursor, heard.added_cursor, heard.line_cursor),
            read_known = CASE WHEN heard.read_through > 0 OR heard.author = ?1 THEN 1 ELSE threads.read_known END,
            read_cursor = CASE WHEN heard.read_through > 0 THEN MAX(threads.read_cursor, heard.cursor) ELSE threads.read_cursor END
        FROM heard WHERE threads.id = heard.thread_id
        """
    static let heardReach = "(CASE WHEN heard.added_cursor > 0 THEN heard.added_cursor ELSE heard.line_cursor END)"
    static let heardWins = "heard.seq > threads.last_seq OR (heard.seq = threads.last_seq AND heard.seq > 0 AND heard.line_cursor > threads.line_cursor)"
    static let channelListHeld = "SELECT 1 FROM channels WHERE id = ?1 AND threads_held = 1"
    static let isWanted = "SELECT 1 FROM wanted WHERE thread_id = ?1"
    static let putWanted = "INSERT OR IGNORE INTO wanted (thread_id, channel_id, cursor) VALUES (?1, ?2, ?3)"
    static let wantedIn = "SELECT thread_id FROM wanted WHERE channel_id = ?1 ORDER BY cursor DESC, thread_id"
    static let forgetWanted = "DELETE FROM wanted WHERE thread_id IN (SELECT id FROM threads)"
    static let forgetWantedIn = "DELETE FROM wanted WHERE channel_id = ?1 AND cursor <= ?2"
    static let forgetWantedThread = "DELETE FROM wanted WHERE thread_id = ?1"
    static let pruneWantedCut = "SELECT cursor FROM wanted ORDER BY cursor DESC LIMIT 1 OFFSET ?1"
    static let pruneWanted = "DELETE FROM wanted WHERE cursor <= ?1"
    static let forgetHeard = "DELETE FROM heard WHERE thread_id IN (SELECT id FROM threads)"
}
#endif
