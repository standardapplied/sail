/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.NameValidator;
import java.io.IOException;
import java.time.Duration;
import java.util.List;
import java.util.Locale;
import java.util.Objects;

/**
 * The session-host wire vocabulary — one sealed hierarchy for both directions. Client to host:
 * create, attach, input, resize, write-token, detach, list, kill, yield, a ticket asked for. Host
 * to client: welcome (the host's boot id), output (carrying the last applied input sequence — the
 * one enabler client-side predictive echo needs), replay bracketing, writer and size changes, flow
 * control, endings, listings, a ticket, and errors.
 */
public sealed interface PtyMessage {

  int PAGE_LIMIT = 16;
  int MAX_COMMAND_BYTES = 32 * 1024;

  /** How long a {@link Ticket} may wait to be presented. */
  Duration TICKET_LIFE = Duration.ofSeconds(30);

  record Hello(String token) implements PtyMessage {}

  /**
   * The host's answer to an admitted {@link Hello}: {@code hostBootId} names this run of the host
   * process, minted at start and shared by every connection until the host restarts, and {@code
   * reads} lists the optional client-to-host frame types, appended fields, and {@link
   * Attach#reads()} behaviors this host honors (the mirror of {@link Attach#reads()}). Served only
   * after identity, never before. An older host that wrote no {@code reads} decodes with an empty
   * list.
   */
  record Welcome(String hostBootId, List<String> reads) implements PtyMessage {

    /**
     * Host reads {@link Presence} (type 17, with M3 no-op semantics) and {@link Attach#shown()}.
     */
    public static final String READ_PRESENCE = "presence";

    /**
     * Host reads {@link Attach#resumeFrom()} and always writes {@link ReplayBegin#offset()} {@code
     * >= 0}.
     */
    public static final String READ_RESUME = "resume";

    /** Host reads {@link Attach#reads()} to enable optional host-to-client frames and behaviors. */
    public static final String READ_ATTACH_READS = "attach_reads";

    /**
     * Host honors {@link Attach#READ_RESIZE_MARK}, echoing {@link Resized} into the writer's stream
     * at the exact causal boundary of a size-changing {@link Resize}.
     */
    public static final String READ_RESIZE_MARK = Attach.READ_RESIZE_MARK;

    /**
     * Host ignores unknown client-to-host frame types after authentication without dropping the
     * connection.
     */
    public static final String READ_IGNORE_UNKNOWN = "ignore_unknown";

    /** Capabilities advertised by this build of the PTY host on every admitted {@link Welcome}. */
    public static final List<String> HOST_READS =
        List.of(
            READ_PRESENCE, READ_RESUME, READ_ATTACH_READS, READ_RESIZE_MARK, READ_IGNORE_UNKNOWN);

    public Welcome {
      hostBootId = Objects.toString(hostBootId, "");
      reads = reads == null ? List.of() : List.copyOf(reads);
    }

    public Welcome(String hostBootId) {
      this(hostBootId, List.of());
    }

    /** Whether this host advertised support for {@code capability}. */
    public boolean reads(String capability) {
      return reads.contains(capability);
    }
  }

  /**
   * Starts a session. {@code room} is the room this session is pinned to — blank for none. The host
   * admits it through its {@link PtyAdmission} gate (the room exists in the session's project and
   * the caller holds its post right) before it rides into the child as {@code SAIL_ROOM_ID}, onto
   * the session's events, and back out on listings. {@code command} is capped at {@link
   * #MAX_COMMAND_BYTES} as encoded on the wire. {@code workspace} names a workspace of the project
   * to run in, its owner's or an admin's to enter; blank (or {@code main}) is the project's own
   * container. {@code agent} names a harness the host starts there, signed in as the workspace's
   * owner, instead of a command: the host composes its command, so {@code command} is then empty.
   */
  record Create(
      String session,
      List<String> command,
      String cwd,
      String project,
      String room,
      int cols,
      int rows,
      String workspace,
      Agent agent)
      implements PtyMessage {

    public Create {
      workspace = workspaceOf(workspace);
      agent = Objects.requireNonNullElse(agent, Agent.NONE);
    }

    /** A session that runs {@code command}, or the login shell when it is empty. */
    public Create(
        String session,
        List<String> command,
        String cwd,
        String project,
        String room,
        int cols,
        int rows,
        String workspace) {
      this(session, command, cwd, project, room, cols, rows, workspace, Agent.NONE);
    }

    /** A session in the project's own container, or on the host when it names no project. */
    public Create(
        String session,
        List<String> command,
        String cwd,
        String project,
        String room,
        int cols,
        int rows) {
      this(session, command, cwd, project, room, cols, rows, "");
    }
  }

  /**
   * The harness a session runs, by its {@code yamlName}, in {@code mode}, one of the harness's own
   * ({@link ai.singlr.sail.harness.Harness#modes}): signed in with its person's stored login, or,
   * {@code inside}, with none handed over, so the person signs in with the harness's own login
   * there, which Sail never holds. A {@code signIn} session runs the harness's own sign-in instead
   * ({@link #signIn}), in no mode and with nothing handed over: it is always {@code inside}. {@link
   * #NONE} for a session that runs a command.
   */
  record Agent(String harness, String mode, boolean inside, boolean signIn) {
    public static final Agent NONE = new Agent("", "", false, false);

    public Agent {
      harness = Objects.toString(harness, "");
      mode = Objects.toString(mode, "");
      inside |= signIn;
    }

    /**
     * A session of {@code harness}'s own sign-in ({@link ai.singlr.sail.harness.SignIn#command}),
     * which the person completes in it and which the harness keeps in their workspace: its command
     * is the harness's, never one a client names.
     */
    public static Agent signIn(String harness) {
      return new Agent(harness, "", false, true);
    }

    /** Whether this names no harness: a session that runs a command. */
    public boolean none() {
      return harness.isEmpty();
    }
  }

  /**
   * The place of a project's template among its workspaces: a session there runs in the instance
   * {@code <project>--tmpl}, as one in a workspace runs in {@code <project>-<workspace>}. No
   * workspace has this name (a workspace's starts with a letter or a digit), and the template's own
   * door admits the editor of its open edit alone.
   */
  String TEMPLATE_PLACE = "-tmpl";

  /** Refuses {@code place} unless it is a workspace's name or the template's place. */
  static void requireValidPlace(String place) {
    if (!TEMPLATE_PLACE.equals(place)) {
      NameValidator.requireValidWorkspaceName(place);
    }
  }

  /**
   * The workspace {@code named} names, blank for the project's own container: none, blank, or the
   * default workspace {@code main}.
   */
  static String workspaceOf(String named) {
    return named == null || named.isBlank() || named.equals("main") ? "" : named;
  }

  /**
   * Attaches to {@code session}, asking for the keyboard when {@code write}. {@code client} names
   * the asking client across its own reconnects, so a write request takes the keyboard back from
   * that client's own lost connection; {@code takes} says the person asked for it now (an open, an
   * explicit attach), which takes it from their own other client too. Without {@code takes} a write
   * request (an automatic reconnect, a restore) never takes it from another live client of theirs.
   * {@code shown} says whether the attachment is actively displayed ({@code true} by default) or
   * parked warm in the background ({@code false}, receiving output without holding the keyboard or
   * counting as attached). {@code resumeFrom}, {@link #NO_RESUME} by default, asks the host to
   * replay only the output bytes written after that monotonic byte offset when the ring still holds
   * it, falling back to a full ring replay otherwise. {@code reads} lists the optional
   * host-to-client frame types added since the baseline protocol that this client decodes (for
   * example {@link #READ_CWD}); absent or empty means none, so older clients never receive an
   * unknown frame type.
   */
  record Attach(
      String session,
      boolean write,
      String client,
      boolean takes,
      boolean shown,
      long resumeFrom,
      List<String> reads)
      implements PtyMessage {

    /** Sentinel for {@link #resumeFrom} requesting a full ring replay (no delta resume). */
    public static final long NO_RESUME = -1L;

    /** Capability name advertised in {@link #reads} when the client decodes {@link Cwd} frames. */
    public static final String READ_CWD = "cwd";

    /**
     * Capability name advertised in {@link #reads} when the client decodes {@link Program} frames.
     */
    public static final String READ_PROGRAM = "program";

    /**
     * Capability name advertised in {@link #reads} when the client wants its own size-changing
     * {@link Resize} marked with a {@link Resized} frame ordered directly in its output stream at
     * the exact point the PTY changed size (M3).
     */
    public static final String READ_RESIZE_MARK = "resize_mark";

    public Attach {
      reads = reads == null ? List.of() : List.copyOf(reads);
    }

    public Attach(
        String session,
        boolean write,
        String client,
        boolean takes,
        boolean shown,
        long resumeFrom) {
      this(session, write, client, takes, shown, resumeFrom, List.of());
    }

    public Attach(String session, boolean write, String client, boolean takes) {
      this(session, write, client, takes, true, NO_RESUME, List.of());
    }

    public Attach(String session, boolean write) {
      this(session, write, "", true, true, NO_RESUME, List.of());
    }

    /** Whether this client advertised support for receiving {@code capability} frames. */
    public boolean reads(String capability) {
      return reads.contains(capability);
    }
  }

  /**
   * Updates whether this attached connection is actively shown ({@code true}) or parked warm in the
   * background ({@code false}): a parked connection keeps receiving live output and exit frames,
   * does not hold the keyboard, and does not count as attached on listings or toward idle stop.
   */
  record Presence(boolean shown) implements PtyMessage {}

  record Input(long seq, byte[] bytes) implements PtyMessage {}

  /**
   * Resizes the session's terminal geometry. Dimensions outside {@code 1..1000} columns by {@code
   * 1..500} rows (matching the client's largest grid) are refused with {@link Err} while keeping
   * the session's current size untouched.
   */
  record Resize(int cols, int rows) implements PtyMessage {
    public static final int MIN_COLS = 1;
    public static final int MAX_COLS = 1000;
    public static final int MIN_ROWS = 1;
    public static final int MAX_ROWS = 500;
    public static final int DEFAULT_COLS = 80;
    public static final int DEFAULT_ROWS = 24;

    /** Whether {@code cols}x{@code rows} lies within {@code 1..1000} by {@code 1..500}. */
    public static boolean isValid(int cols, int rows) {
      return cols >= MIN_COLS && cols <= MAX_COLS && rows >= MIN_ROWS && rows <= MAX_ROWS;
    }

    /** Human-readable refusal for dimensions outside {@code 1..1000} by {@code 1..500}. */
    public static String invalidMessage(int cols, int rows) {
      return "Invalid terminal size "
          + cols
          + "x"
          + rows
          + "; cols must be "
          + MIN_COLS
          + ".."
          + MAX_COLS
          + " and rows must be "
          + MIN_ROWS
          + ".."
          + MAX_ROWS
          + ".";
    }

    /** Refuses dimensions outside {@code 1..1000} columns by {@code 1..500} rows. */
    public static void requireValid(int cols, int rows) {
      if (!isValid(cols, rows)) {
        throw new IllegalArgumentException(invalidMessage(cols, rows));
      }
    }
  }

  record TakeWrite() implements PtyMessage {}

  record Detach() implements PtyMessage {}

  /**
   * Asks for one page of the caller's sessions, in name order, strictly after {@code after} (blank
   * for the first page) and at most {@code limit} long. The host clamps {@code limit} to {@link
   * #PAGE_LIMIT} and bounds a session's command at creation to {@link #MAX_COMMAND_BYTES} of wire
   * bytes, so a full page always fits one frame however many sessions exist. {@code credential},
   * blank for the connection's own, is the one an API request carries: the box's own process asks
   * for its caller, and the host resolves it and decides as it decides that caller's attach.
   */
  record ListSessions(String after, int limit, String credential) implements PtyMessage {
    public ListSessions(String after, int limit) {
      this(after, limit, "");
    }
  }

  record Kill(String session) implements PtyMessage {}

  /**
   * Ends a live session on behalf of something that displaced it — a dispatch reserving the repos
   * its conversation works in. Admitted only for the host's dispatch authority — the credential the
   * host mints at start, the one principal that may yield and do nothing else — never for an owner
   * or admin, whose verb is {@link Kill}. Idempotent: a session that is not live has nothing to end
   * and answers {@code Ok}. Unlike a kill, every attached client first sees {@code reason} as a
   * terminal line in the stream, and the session ends with that reason rather than the child's exit
   * status, so the room's ending event names why. {@code record} is what happened, said once in the
   * past tense, which a listing gives while the ended session is kept; blank for the host to say it
   * from {@code reason}.
   */
  record Yield(String session, String reason, String record) implements PtyMessage {
    public Yield(String session, String reason) {
      this(session, reason, "");
    }
  }

  /**
   * Ends every live session in workspace {@code workspace} of {@code project}, each as a {@link
   * Yield} ends one, and every files connection to it, each told {@code record}: the dispatch
   * authority's alone, sent as the workspace is stopped or deleted.
   */
  record YieldWorkspace(String project, String workspace, String reason, String record)
      implements PtyMessage {}

  /**
   * What a {@link Ticket} lets its holder do: open a session in a project, attach to one, or read
   * the files of a workspace.
   */
  enum TicketAction {
    OPEN,
    ATTACH,
    FILES;

    /** The action as the wire and the API name it. */
    public String wire() {
      return name().toLowerCase(Locale.ROOT);
    }

    /** The action {@code wire} names, refused when it names none. */
    public static TicketAction of(String wire) throws IOException {
      for (var action : values()) {
        if (action.wire().equals(wire)) {
          return action;
        }
      }
      throw new IOException(
          "A ticket opens, attaches or reads files; '" + wire + "' is none of them.");
    }
  }

  /**
   * Asks for a ticket that lets the holder of {@code credential}, the API caller's own bearer, take
   * {@code action} on {@code target} (a project to open a session in, or a session to attach to)
   * once, over the host's TCP listener. The host resolves the credential itself, for this decision
   * alone, decides it as it decides that open or attach, and answers a {@link Ticket} or a {@link
   * TicketRefused}. The connection that asks admits no one by it.
   */
  record IssueTicket(TicketAction action, String target, String credential, String workspace)
      implements PtyMessage {

    public IssueTicket {
      workspace = workspaceOf(workspace);
    }

    /** A ticket for the project's own container, or to attach to a session. */
    public IssueTicket(TicketAction action, String target, String credential) {
      this(action, target, credential, "");
    }

    @Override
    public String toString() {
      return "IssueTicket[action=" + action + ", target=" + target + "]";
    }
  }

  /**
   * A ticket: presented as the {@link Hello} token of one TCP connection within {@link
   * #TICKET_LIFE}, it admits that connection for the action and target it was issued for, and
   * nothing else.
   */
  record Ticket(String ticket) implements PtyMessage {
    @Override
    public String toString() {
      return "Ticket[]";
    }
  }

  /** What kind of refusal a ticket request met, which the API answers with its own status. */
  enum TicketRefusal {
    INVALID,
    NOT_FOUND,
    FORBIDDEN,
    LIMITED,
    UNAVAILABLE,
    STOPPED;

    /** The kind as the wire names it. */
    public String wire() {
      return name().toLowerCase(Locale.ROOT);
    }

    /** The kind {@code wire} names, refused when it names none. */
    public static TicketRefusal of(String wire) throws IOException {
      for (var kind : values()) {
        if (kind.wire().equals(wire)) {
          return kind;
        }
      }
      throw new IOException("Corrupt pty frame: a ticket refusal of kind '" + wire + "'.");
    }
  }

  /**
   * A ticket request refused: what kind of refusal, what happened, and what to do about it, kept
   * apart as a refusal's are, so the API answers the reason and the typed remedy as they are.
   */
  record TicketRefused(TicketRefusal kind, String reason, Remedy remedy) implements PtyMessage {
    public TicketRefused(TicketRefusal kind, String reason) {
      this(kind, reason, Remedy.NONE);
    }

    /** {@code err}'s reason and remedy, heard as {@code kind}. */
    public TicketRefused(TicketRefusal kind, Err err) {
      this(kind, err.reason(), err.remedy());
    }
  }

  /**
   * {@code bytes} of save {@code id} ({@link FilesWrite}) at {@code offset}, in order, at most 64
   * KiB.
   */
  record PutChunk(int id, long offset, byte[] bytes) implements PtyMessage {}

  /** Save {@code id} is whole: its SHA-256, which the host checks before it writes the file. */
  record PutEnd(int id, byte[] sha256) implements PtyMessage {}

  /** Save {@code id}, its end not yet sent, is abandoned: the host keeps nothing of it. */
  record PutCancel(int id) implements PtyMessage {}

  /**
   * A frame answering request {@code id}, which says by its own type and flags whether it is the
   * request's last answer: once it is sent, the id is free again for the client's next request. A
   * request's id, and its answers', is always the component {@code int id}.
   */
  sealed interface Answer extends PtyMessage {
    int id();

    /** Whether no further frame answers this request. */
    boolean last();
  }

  /** The host holds {@code received} bytes of save {@code id}: the client may send more. */
  record PutAck(int id, long received) implements Answer {
    @Override
    public boolean last() {
      return false;
    }
  }

  /**
   * Lists folder {@code path} of a files ticket's workspace, an absolute path under its home: one
   * or more {@link FilesListing} frames, or a {@link FilesRefused}. {@code id} is the client's, one
   * per request under way.
   */
  record FilesList(int id, String path) implements PtyMessage {}

  /** What {@code path} is: a {@link FilesEntry}, or a {@link FilesRefused}. */
  record FilesStat(int id, String path) implements PtyMessage {}

  /**
   * Reads at most {@code length} bytes of file {@code path} from {@code offset}: {@link FilesData}
   * frames of at most {@link #FILE_CHUNK} bytes, the last one at the file's end saying so, or a
   * {@link FilesRefused}.
   */
  record FilesRead(int id, String path, long offset, long length) implements PtyMessage {}

  /** Ends request {@code id}, under way or waiting, unanswered from now on. */
  record FilesCancel(int id) implements PtyMessage {}

  /**
   * Replaces the connection's whole watch set: each path is watched from the version the client
   * holds of it, so a change made before the watch took it is reported all the same.
   */
  record FilesWatch(List<Watched> paths) implements PtyMessage {
    public FilesWatch {
      paths = List.copyOf(paths);
    }
  }

  /** A watched path and the version the client holds of it, blank for one it holds as missing. */
  record Watched(String path, String version) {}

  /**
   * Entries of the folder request {@code id} lists, at {@code version}, in no order: {@code more}
   * while frames of it follow, and on its last frame {@code truncated} when the folder holds more
   * than {@link #LISTING_CAP} entries, of which this is the first {@link #LISTING_CAP}.
   */
  record FilesListing(
      int id, String version, List<FileEntry> entries, boolean more, boolean truncated)
      implements Answer {
    public FilesListing {
      entries = List.copyOf(entries);
    }

    @Override
    public boolean last() {
      return !more;
    }
  }

  /** What request {@code id}'s path is, and its version. */
  record FilesEntry(int id, FileEntry entry, String version) implements Answer {
    @Override
    public boolean last() {
      return true;
    }
  }

  /**
   * The next bytes request {@code id} reads, at the version the file had when the read began;
   * {@code eof} on the last frame when it reached the file's end. The last frame alone carries
   * {@code digest}, the SHA-256 in hex of every byte the read sent, which the workspace hashed
   * again from the file after sending them and found the same: the read's bytes are the file's at
   * one moment, and the digest is their content version. Blank on every frame before the last.
   * {@code whole}, on the last frame alone, says the read ran from 0 to the file's end, so its
   * digest is the whole file's: the only one a save takes as its base. The frame with the digest is
   * the read's last answer.
   */
  record FilesData(int id, String version, byte[] bytes, boolean eof, boolean whole, String digest)
      implements Answer {
    @Override
    public boolean last() {
      return !digest.isEmpty();
    }
  }

  /** These watched paths changed: the client reads them again. */
  record FilesChanged(List<String> paths) implements PtyMessage {
    public FilesChanged {
      paths = List.copyOf(paths);
    }
  }

  /** The watch is live: said each second it runs. */
  record FilesTick() implements PtyMessage {}

  /** Request {@code id} refused, in a sentence naming the file and the reason. */
  record FilesRefused(int id, FilesRefusal kind, String message) implements Answer {
    @Override
    public boolean last() {
      return true;
    }
  }

  /**
   * Saves {@code size} bytes as file {@code path}, then sent as {@link PutChunk} frames of the same
   * {@code id}, a window of two unacknowledged ({@link PutAck}), and a {@link PutEnd} with their
   * SHA-256: written over the file only while its whole content is still {@code base}, the SHA-256
   * in lowercase hex a whole read of it answered ({@link FilesData#digest}), or made anew only
   * while no name {@code path} exists when {@code base} is {@link #ABSENT}. {@code seen} is the
   * version that read answered, which lets a save refuse early, never accept; blank with {@link
   * #ABSENT}. Answered {@link FilesWritten}, {@link FilesConflict} or {@link FilesRefused};
   * cancelled by {@link FilesCancel}.
   */
  record FilesWrite(int id, String path, String base, String seen, long size)
      implements PtyMessage {}

  /**
   * Makes {@code path} anew, a folder when {@code folder}, else an empty file: {@link FilesDone}.
   */
  record FilesCreate(int id, String path, boolean folder) implements PtyMessage {}

  /** Moves {@code from} to {@code to}, never over a name already there: {@link FilesDone}. */
  record FilesMove(int id, String from, String to) implements PtyMessage {}

  /** Removes {@code path}, a folder with all it holds: {@link FilesDone}. */
  record FilesRemove(int id, String path) implements PtyMessage {}

  /**
   * Write {@code id} is the file's whole content now: {@code digest} is its SHA-256, the next
   * save's base, and {@code version} its version after the save.
   */
  record FilesWritten(int id, String digest, String version) implements Answer {
    @Override
    public boolean last() {
      return true;
    }
  }

  /**
   * Write {@code id} wrote nothing: the file's content is {@code digest} now, not the one it was
   * based on, or {@link #ABSENT} when it is gone; the person chooses.
   */
  record FilesConflict(int id, String digest) implements Answer {
    @Override
    public boolean last() {
      return true;
    }
  }

  /** Create, move or remove {@code id} is done. */
  record FilesDone(int id) implements Answer {
    @Override
    public boolean last() {
      return true;
    }
  }

  /**
   * Asks what differs from {@code HEAD} in each of the workspace's repositories, and what git
   * ignores there: {@link FilesChangeList} frames, or a {@link FilesRefused}.
   */
  record FilesChanges(int id) implements PtyMessage {}

  /**
   * Part of request {@code id}'s answer: repository {@code root}, on {@code branch}, the {@code
   * entries} that differ from its {@code HEAD} and the paths git {@code ignored} there, each path
   * absolute, an ignored folder one path with nothing beneath it; or, for a repository git refused,
   * {@code failure}, a sentence with git's own words, and nothing listed. Blank for one git read.
   * One repository's frames come together, and every repository has one at least; {@code truncated}
   * says its lists were cut at {@link #CHANGES_CAP}, or at the answer's bytes; {@code more} while
   * frames of the answer follow. {@code tookMillis}, on every frame, is how long the answer took to
   * make.
   */
  record FilesChangeList(
      int id,
      long tookMillis,
      String root,
      String branch,
      String failure,
      List<Change> entries,
      List<String> ignored,
      boolean truncated,
      boolean more)
      implements Answer {
    public FilesChangeList {
      entries = List.copyOf(entries);
      ignored = List.copyOf(ignored);
    }

    @Override
    public boolean last() {
      return !more;
    }
  }

  /** A path that differs from {@code HEAD}, how, and a rename's {@code from}, blank for others. */
  record Change(String path, ChangeState state, String from) {}

  /** How a path differs from {@code HEAD}. */
  enum ChangeState {
    MODIFIED,
    ADDED,
    DELETED,
    RENAMED,
    UNTRACKED,
    CONFLICTED;

    /** The state as the wire names it. */
    public String wire() {
      return name().toLowerCase(Locale.ROOT);
    }

    /** The state {@code wire} names, refused when it names none. */
    public static ChangeState of(String wire) throws IOException {
      for (var state : values()) {
        if (state.wire().equals(wire)) {
          return state;
        }
      }
      throw new IOException("Corrupt pty frame: a change of state '" + wire + "'.");
    }
  }

  /**
   * Asks for {@code path}'s change against {@code HEAD} as a unified diff: {@link FilesDiffData}
   * frames, or a {@link FilesRefused}.
   */
  record FilesDiff(int id, String path) implements PtyMessage {}

  /**
   * The next bytes of request {@code id}'s diff, at most {@link #FILE_CHUNK}; {@code eof} on its
   * last frame. A diff, never a file's content: it carries no version and no digest.
   */
  record FilesDiffData(int id, byte[] bytes, boolean eof) implements Answer {
    @Override
    public boolean last() {
      return eof;
    }
  }

  /**
   * Opens a drop on a files connection, its first frame, after which it carries drop frames alone:
   * {@code items} entries of {@code bytes} bytes in all, landing in folder {@code folder}, or in
   * the drops folder of the person's own live terminal session {@code session} when {@code folder}
   * is blank. {@code tops} names every top-level item the entries make; one whose name is taken
   * lands beside it, as "name 2". Answered {@link DropReady} or {@link FilesRefused}, id 0.
   */
  record DropBegin(String folder, String session, long items, long bytes, List<String> tops)
      implements PtyMessage {
    public DropBegin {
      tops = List.copyOf(tops);
    }
  }

  /**
   * The drop is staged and its bytes may come: {@code transfer} resumes it on a new connection, and
   * {@code free} is the bytes free where it lands.
   */
  record DropReady(String transfer, long free) implements PtyMessage {}

  /**
   * The drop's next entry: {@code path} under the drop's folder, a folder or a file of {@code size}
   * bytes, executable or not, modified at {@code mtimeSeconds}. A file's bytes follow as {@link
   * DropBytes} frames, then its {@link DropFileEnd}.
   */
  record DropEntry(String path, boolean folder, boolean executable, long mtimeSeconds, long size)
      implements PtyMessage {}

  /**
   * The next bytes of the file under way, at most {@link #DROP_CHUNK} of them once inflated; a
   * {@code deflated} chunk is raw deflate, whole in itself.
   */
  record DropBytes(boolean deflated, byte[] bytes) implements PtyMessage {}

  /** The file under way is all sent; {@code sha256} is the digest of its bytes. */
  record DropFileEnd(byte[] sha256) implements PtyMessage {}

  /**
   * The host holds {@code entry} whole entries of the drop and {@code received} bytes of the next:
   * said as bytes arrive, and in answer to a {@link DropResume}, where the client sends that entry
   * again and its bytes from {@code received}.
   */
  record DropProgress(long entry, long received) implements PtyMessage {}

  /**
   * Every entry of the drop is sent: answered {@link DropLanded}, {@link DropInPlace} or {@link
   * FilesRefused}.
   */
  record DropEnd() implements PtyMessage {}

  /** The drop landed: each top-level item under the name it has now, in the order begun. */
  record DropLanded(List<String> names) implements PtyMessage {
    public DropLanded {
      names = List.copyOf(names);
    }
  }

  /**
   * The drop is not landed, yet {@code landed} of its top-level items are in place, the first ones
   * begun, {@code names} the first {@link #DROP_NAMES} of them under the names they have now, in
   * the order begun, and {@code message} says what is not: {@link FilesRefusal#PARTLY}, the rest
   * not put in place; {@link FilesRefusal#UNSURE}, at least {@code landed} in place, and any of the
   * rest may be, its landing still running or not counted, so none is to be sent again; {@link
   * FilesRefusal#UNFLUSHED}, every item in place, but the workspace's disk did not finish saving
   * them.
   */
  record DropInPlace(FilesRefusal kind, long landed, List<String> names, String message)
      implements PtyMessage {
    public DropInPlace {
      names = List.copyOf(names);
    }
  }

  /** The most names one {@link DropInPlace} carries; its count says how many are in place. */
  int DROP_NAMES = 1_000;

  /** The client stops the drop: nothing of it is left. */
  record DropCancel() implements PtyMessage {}

  /**
   * Continues drop {@code transfer}, whose connection was lost, on this one: answered {@link
   * DropProgress}, or {@link FilesRefused} as not resumable.
   */
  record DropResume(String transfer) implements PtyMessage {}

  /** The most bytes one {@link DropBytes} frame carries once inflated. */
  int DROP_CHUNK = 512 << 10;

  /** The version of a file that is not there: a write's base, or a conflict's present. */
  String ABSENT = "absent";

  /** The most entries a listing carries. */
  int LISTING_CAP = 50_000;

  /** The most entries, and the most ignored paths, one repository's changes carry. */
  int CHANGES_CAP = 5_000;

  /** The most bytes one {@link FilesData} or {@link FilesDiffData} frame carries. */
  int FILE_CHUNK = 256 << 10;

  /**
   * One entry of a folder: its {@code name}, its {@code kind}, a link's {@code target} kind ({@link
   * FileKind#NONE} for any other), its own size and modification time in nanoseconds since the
   * epoch, and its permission bits.
   */
  record FileEntry(
      String name, FileKind kind, FileKind target, long size, long mtimeNanos, int mode) {}

  /**
   * What an entry is: a file, a folder, a link, or another kind (a pipe, a socket, a device); and
   * what a link leads to, which may also be nothing or itself.
   */
  enum FileKind {
    NONE,
    FILE,
    FOLDER,
    LINK,
    OTHER,
    MISSING,
    LOOP;

    /** The kind as the wire names it, blank for {@link #NONE}. */
    public String wire() {
      return this == NONE ? "" : name().toLowerCase(Locale.ROOT);
    }

    /** The kind {@code wire} names, refused when it names none. */
    public static FileKind of(String wire) throws IOException {
      for (var kind : values()) {
        if (kind.wire().equals(wire)) {
          return kind;
        }
      }
      throw new IOException("Corrupt pty frame: a file of kind '" + wire + "'.");
    }
  }

  /** Why a files request was refused. */
  enum FilesRefusal {
    NOT_FOUND,
    NOT_PERMITTED,
    OUTSIDE_HOME,
    IS_FOLDER,
    NOT_A_FOLDER,
    NOT_A_FILE,
    LOOP,
    CHANGED,
    EXISTS,
    NO_SPACE,
    TOO_LARGE,
    PARTLY_REMOVED,
    UNSAFE,
    NO_GIT,
    NO_REPOSITORY,
    BINARY,
    FILTERED,
    BUSY,
    NOT_RESUMABLE,
    PARTLY,
    UNSURE,
    UNFLUSHED,
    FAILED;

    /** The kind as the wire names it. */
    public String wire() {
      return name().toLowerCase(Locale.ROOT);
    }

    /** The kind {@code wire} names, refused when it names none. */
    public static FilesRefusal of(String wire) throws IOException {
      for (var kind : values()) {
        if (kind.wire().equals(wire)) {
          return kind;
        }
      }
      throw new IOException("Corrupt pty frame: a files refusal of kind '" + wire + "'.");
    }
  }

  record Output(long lastInputSeq, byte[] bytes) implements PtyMessage {}

  /**
   * Brackets the start of a replay: {@code safe} when the replay begins on a clean terminal
   * boundary, {@code resumed} when this is a byte-offset delta from the client's {@link
   * Attach#resumeFrom()} (so the client must not clear its screen before applying the replayed
   * bytes), and {@code offset}, the session's monotonic output byte count at the end of the replay
   * snapshot, immediately before subsequent live {@link Output} frames begin.
   *
   * <p>A host that reads {@link Presence} always writes {@code offset >= 0} on every replay (live
   * attach, delta resync, overflow resync, and ended-session attach). {@link Attach#NO_RESUME}
   * ({@code -1}) is accepted only when decoding frames from an older pre-I18 peer that omitted
   * {@code offset}; clients may treat an absent or negative offset as indicating a host that does
   * not read {@link Presence}.
   */
  record ReplayBegin(boolean safe, boolean resumed, long offset) implements PtyMessage {
    public ReplayBegin {
      if (offset < Attach.NO_RESUME) {
        throw new IllegalArgumentException(
            "Invalid replay offset " + offset + "; offset must be >= " + Attach.NO_RESUME + ".");
      }
    }
  }

  record ReplayEnd() implements PtyMessage {}

  /**
   * The session shell's current working directory, as an absolute POSIX path. Sent by the host
   * during replay (after replayed output, right before {@link ReplayEnd}) when known, and broadcast
   * on each subsequent change, strictly to subscribers that advertised {@link Attach#READ_CWD} in
   * {@link Attach#reads()}.
   */
  record Cwd(String path) implements PtyMessage {
    public Cwd {
      path = Objects.toString(path, "");
    }
  }

  /**
   * The program currently holding the session's foreground process group, as basenames only ({@code
   * argv0} and optional {@code argv1} script name for runtimes like {@code node}, {@code bun}, or
   * {@code python}; full arguments are never carried). Two empty strings ({@link #NONE}) mean the
   * shell itself is in front. Sent by the host during replay (after replayed output, right before
   * {@link ReplayEnd}) when known, and broadcast on each subsequent change, strictly to subscribers
   * that advertised {@link Attach#READ_PROGRAM} in {@link Attach#reads()}.
   */
  record Program(String argv0, String argv1) implements PtyMessage {

    /** The shell itself is in front (or no foreground program has been observed). */
    public static final Program NONE = new Program("", "");

    public Program {
      argv0 = Objects.toString(argv0, "");
      argv1 = Objects.toString(argv1, "");
    }

    /** Whether no foreground program is named (two empty strings). */
    public boolean isEmpty() {
      return argv0.isEmpty() && argv1.isEmpty();
    }
  }

  /**
   * The strongest unread attention signal observed in a session's output while no shown client was
   * watching: {@code kind} is one of {@code "bell"}, {@code "notification"}, {@code "blocked"},
   * {@code "done"}, or {@code "error"} (blank for {@link #NONE}); {@code why} is {@code
   * "permission"}, {@code "question"}, or {@code "auth"} when {@code kind} is {@code "blocked"}
   * (blank otherwise); {@code title} and {@code body} carry sanitized untrusted text when provided;
   * {@code atMillis} is the epoch millisecond timestamp when raised (0 for {@link #NONE}).
   */
  record Attention(String kind, String why, String title, String body, long atMillis) {

    /** No unread attention. */
    public static final Attention NONE = new Attention("", "", "", "", 0L);

    public Attention {
      kind = Objects.toString(kind, "");
      why = Objects.toString(why, "");
      title = Objects.toString(title, "");
      body = Objects.toString(body, "");
    }

    /** Whether no unread attention is present. */
    public boolean isEmpty() {
      return kind.isEmpty();
    }
  }

  /**
   * {@code fde} holds the keyboard now; {@code yours} when it is the receiving connection that
   * holds it, so two clients of one person each know which of them types.
   */
  record WriterChanged(String fde, boolean yours) implements PtyMessage {}

  record Resized(int cols, int rows) implements PtyMessage {}

  record Paused() implements PtyMessage {}

  record Continued() implements PtyMessage {}

  record SessionEnded(String reason) implements PtyMessage {}

  /**
   * One listed session. {@code name} is reusable across lives; {@code instanceId} names this life
   * of it (see {@link PtySession.Origin}), so two corpses of one name are distinguishable. {@code
   * command} is the child as requested (the default login shell when none was), so a client can
   * tell an agent session from a plain shell; {@code room} is blank when the session is not
   * room-bound, {@code project} when it is in none, and {@code workspace} when it runs in the
   * project's own container; {@code opener} is the person who opened it, {@code createdAtMillis}
   * when, and {@code endedReason} why it ended, blank while it lives. {@code agent} is the harness
   * it runs, {@link Agent#NONE} for a command, whose {@code command} is then the harness's own,
   * never what started it.
   */
  record SessionInfo(
      String name,
      String instanceId,
      boolean live,
      int attached,
      String writerFde,
      String room,
      List<String> command,
      String project,
      String workspace,
      String opener,
      long createdAtMillis,
      String endedReason,
      Agent agent,
      Program program,
      Attention attention)
      implements PtyMessage {

    public SessionInfo {
      agent = Objects.requireNonNullElse(agent, Agent.NONE);
      program = Objects.requireNonNullElse(program, Program.NONE);
      attention = Objects.requireNonNullElse(attention, Attention.NONE);
    }

    /** A session whose unread attention is not reported (backward-compatible constructor). */
    public SessionInfo(
        String name,
        String instanceId,
        boolean live,
        int attached,
        String writerFde,
        String room,
        List<String> command,
        String project,
        String workspace,
        String opener,
        long createdAtMillis,
        String endedReason,
        Agent agent,
        Program program) {
      this(
          name,
          instanceId,
          live,
          attached,
          writerFde,
          room,
          command,
          project,
          workspace,
          opener,
          createdAtMillis,
          endedReason,
          agent,
          program,
          Attention.NONE);
    }

    /** A session whose foreground program is not reported (backward-compatible constructor). */
    public SessionInfo(
        String name,
        String instanceId,
        boolean live,
        int attached,
        String writerFde,
        String room,
        List<String> command,
        String project,
        String workspace,
        String opener,
        long createdAtMillis,
        String endedReason,
        Agent agent) {
      this(
          name,
          instanceId,
          live,
          attached,
          writerFde,
          room,
          command,
          project,
          workspace,
          opener,
          createdAtMillis,
          endedReason,
          agent,
          Program.NONE,
          Attention.NONE);
    }

    /** A session in no workspace, its opener unsaid. */
    public SessionInfo(
        String name,
        String instanceId,
        boolean live,
        int attached,
        String writerFde,
        String room,
        List<String> command) {
      this(
          name,
          instanceId,
          live,
          attached,
          writerFde,
          room,
          command,
          "",
          "",
          "",
          0,
          "",
          Agent.NONE,
          Program.NONE,
          Attention.NONE);
    }

    /**
     * This session, run in workspace {@code workspace} of {@code project} (blank for the project's
     * own container) and opened by {@code opener}.
     */
    public SessionInfo placed(String project, String workspace, String opener) {
      return new SessionInfo(
          name,
          instanceId,
          live,
          attached,
          writerFde,
          room,
          command,
          project,
          workspace,
          opener,
          createdAtMillis,
          endedReason,
          agent,
          program,
          attention);
    }

    /** This session, opened at {@code createdAtMillis} and ended for {@code endedReason}. */
    public SessionInfo lived(long createdAtMillis, String endedReason) {
      return new SessionInfo(
          name,
          instanceId,
          live,
          attached,
          writerFde,
          room,
          command,
          project,
          workspace,
          opener,
          createdAtMillis,
          endedReason,
          agent,
          program,
          attention);
    }

    /** This session, running {@code agent}. */
    public SessionInfo running(Agent agent) {
      return new SessionInfo(
          name,
          instanceId,
          live,
          attached,
          writerFde,
          room,
          command,
          project,
          workspace,
          opener,
          createdAtMillis,
          endedReason,
          agent,
          program,
          attention);
    }

    /** This session, with {@code program} currently in front. */
    public SessionInfo inFront(Program program) {
      return new SessionInfo(
          name,
          instanceId,
          live,
          attached,
          writerFde,
          room,
          command,
          project,
          workspace,
          opener,
          createdAtMillis,
          endedReason,
          agent,
          program,
          attention);
    }

    /** This session, with unread {@code attention} raised while no shown client was watching. */
    public SessionInfo alerting(Attention attention) {
      return new SessionInfo(
          name,
          instanceId,
          live,
          attached,
          writerFde,
          room,
          command,
          project,
          workspace,
          opener,
          createdAtMillis,
          endedReason,
          agent,
          program,
          attention);
    }
  }

  /** One page of sessions; {@code next} is blank on the last page, else the cursor to continue. */
  record Sessions(List<SessionInfo> sessions, String next) implements PtyMessage {}

  record Ok() implements PtyMessage {}

  /**
   * A refusal: what happened, naming no command, and what to do about it, each command kept as data
   * so the client that prints it renders it for its own reader; never one flattened into the other.
   * {@code code} is its kind as the API's error codes name it ({@code login_not_stored}), blank for
   * a refusal no client acts on by kind.
   */
  record Err(String reason, Remedy remedy, String code) implements PtyMessage {
    public Err {
      code = Objects.toString(code, "");
    }

    public Err(String reason, Remedy remedy) {
      this(reason, remedy, "");
    }

    public Err(String reason) {
      this(reason, Remedy.NONE);
    }

    /** The refusal {@code failure} is: its reason, its remedy and its kind as they are. */
    public static Err of(Throwable failure) {
      return new Err(
          Remedied.reasonOf(failure),
          Remedied.remedyOf(failure),
          failure instanceof Remedied remedied ? remedied.code() : "");
    }

    /** The refusal as an account whose own plain {@code sail} runs reads it. */
    public String message() {
      return Remedied.message(reason, remedy);
    }
  }
}
