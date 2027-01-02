/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.identity.Actor;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Each thread's own computer ({@code thread_computers}, V5): at most one a thread, which workspace
 * of which project it is, its state, and why its last make or start failed, which only its owner is
 * told. Every change of state is one {@code BEGIN IMMEDIATE} transaction that appends one shared
 * {@code computer.changed} to the thread's own audience, moving neither {@code last} nor {@code
 * activity}. Each is a compare-and-set on the state it changes (and the end of a make on its
 * attempt too), so a start, the turn that asks, the lifecycle's pass and a restart never overwrite
 * a newer word than their own.
 */
public final class ComputerStore {

  /** A computer's state; {@code gone} is told as {@code none}. */
  public enum State {
    STARTING("starting"),
    RUNNING("running"),
    STOPPED("stopped"),
    FAILED("failed"),
    GONE("gone");

    private final String wire;

    State(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<State> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }

    /** Whether a start is under way or done: one in either is not started again. */
    public boolean up() {
      return this == STARTING || this == RUNNING;
    }
  }

  /**
   * A thread its owner reads for its computer: the project its channel's Environment is ({@link
   * EnvironmentStore}; null while it has none), which a new computer is a workspace of, and the
   * current version of that project's template as the box last read it ({@code templateCurrent},
   * null when none is known), its computer (null while it never had one), why its last make or
   * start failed (null unless it is {@code failed}), and why its last stop or delete left it
   * unchanged (null until one does, cleared on the next state change).
   */
  public record Owned(
      String threadId,
      String project,
      String templateCurrent,
      String ownerId,
      ThreadStore.Computer computer,
      String reason,
      ComputerEnd ended,
      String runnerId,
      boolean fromChannel) {}

  /**
   * What {@link #begin} found or did: the thread's computer after it, and whether it began a make
   * or a start ({@code attempt} that one's number), or found one starting or running already.
   */
  public record Begun(ThreadStore.Computer computer, boolean begun, long attempt) {}

  /**
   * A make or start under way: thread {@code threadId}'s computer, its owner's, attempt n; {@code
   * title} the thread's, which names a computer it makes in its owner's Workspaces list.
   */
  public record Job(
      String threadId,
      String ownerId,
      String title,
      ThreadStore.Computer computer,
      long attempt,
      boolean pinLocal) {}

  /**
   * A running or stopped computer as the lifecycle decides it: whether its thread's agent has a
   * turn open and when its last one ended, its task's stage and since when (both null off the
   * board), whether its owner still acts in the thread, when its owner marked the thread done (null
   * when open), whether it is the pinned desk of an enabled routine, whether it was created by a
   * one-off {@code new_thread} routine run, and whether a routine run in the thread is active
   * ({@code queued}, {@code running}, or {@code waiting_approval}).
   */
  public record Tended(
      String threadId,
      String ownerId,
      ThreadStore.Computer computer,
      boolean turnOpen,
      Instant lastTurn,
      Task.Stage stage,
      Instant stageAt,
      boolean ownerActs,
      Instant ownerDoneAt,
      boolean routineDesk,
      boolean routineNewThread,
      boolean activeRoutineRun) {}

  /** Refused: {@code running} of the owner's computers of their own are up, the cap or more. */
  public static final class OverCap extends MessagingConflictException {
    /**
     * How many of the owner's running computers' threads the refusal names by title, the rest
     * counted: all of them at the cap a box has unless it says otherwise, and twice that.
     */
    static final int NAMED = 8;

    private final long running;

    /**
     * The owner's refusal, naming by title the threads whose computers run ({@code titles}, newest
     * first), their own, so naming them tells them nothing they may not see, and sending them to
     * one of those threads to stop it.
     */
    OverCap(long running, List<String> titles) {
      super(
          "You have "
              + computers(running)
              + " running, in "
              + named(titles, running)
              + (running == 1 ? ". Stop it" : ". Stop one")
              + " in its thread first.");
      this.running = running;
    }

    /** {@code count} sandboxes, in words: "1 sandbox", "4 sandboxes". */
    public static String computers(long count) {
      return count + (count == 1 ? " sandbox" : " sandboxes");
    }

    private static String named(List<String> titles, long running) {
      var names =
          titles.stream()
              .limit(NAMED)
              .map(title -> title.isBlank() ? "an untitled thread" : "\u201c" + title + "\u201d")
              .toList();
      var more = running - names.size();
      return more > 0
          ? String.join(", ", names) + " and " + more + " more"
          : names.size() == 1
              ? names.getFirst()
              : String.join(", ", names.subList(0, names.size() - 1)) + " and " + names.getLast();
    }

    public long running() {
      return running;
    }
  }

  /** Refused: another thread's computer of the project is named {@code name}. */
  public static final class NameTaken extends MessagingConflictException {
    private final String name;

    NameTaken(String name) {
      super("Another thread's computer is named " + name + ".");
      this.name = name;
    }

    public String name() {
      return name;
    }
  }

  /** The computer went since its caller read it, which decided on no new one: read it again. */
  public static final class Changed extends MessagingConflictException {
    public Changed() {
      super("This thread's computer changed meanwhile: ask again.");
    }
  }

  private record Found(
      String project,
      String current,
      String reason,
      String endedVerb,
      String endedReason,
      String runnerId,
      boolean fromChannel) {
    ComputerEnd ended() {
      return ComputerEnd.of(endedVerb, endedReason);
    }
  }

  private static final String FOUND_SQL =
      """
      SELECT COALESCE(t.template, e.project, dt.project),
             COALESCE(
                 tp.template_current,
                 CASE WHEN t.template IS NULL THEN e.template_current END,
                 CASE WHEN t.template IS NULL AND e.channel_id IS NULL THEN dt.template_current END),
             h.reason, h.ended_verb, h.ended_reason, h.runner_id,
             CASE WHEN t.template IS NULL THEN 1 ELSE 0 END
      FROM threads t
      LEFT JOIN channel_environments e ON e.channel_id = t.channel_id
      LEFT JOIN default_template dt ON dt.id = 1 AND e.channel_id IS NULL
      LEFT JOIN templates tp ON tp.slug = COALESCE(t.template, e.project, dt.project)
      LEFT JOIN thread_computers h ON h.thread_id = t.id
      WHERE t.id = ?1""";

  /** How many of person {@code ?1}'s own computers but thread {@code ?2}'s are up. */
  private static final String UP_SQL =
      """
      SELECT COUNT(*)
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      WHERE t.owner_id = ?1 AND h.thread_id <> ?2 AND h.shared = 0
        AND h.state IN ('starting', 'running')""";

  /** The titles of person {@code ?1}'s threads but {@code ?2} whose own computers are up. */
  private static final String UP_TITLES_SQL =
      """
      SELECT t.title
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      WHERE t.owner_id = ?1 AND h.thread_id <> ?2 AND h.shared = 0
        AND h.state IN ('starting', 'running')
      ORDER BY h.since DESC, h.thread_id
      LIMIT ?3""";

  private static final String NAME_TAKEN_SQL =
      """
      SELECT 1 FROM thread_computers
      WHERE project = ?1 AND workspace = ?2 AND shared = 0 AND state <> 'gone'
        AND thread_id <> ?3""";

  static final String WAITING_OF_SQL =
      """
      SELECT t.id FROM threads t
      WHERE t.owner_id = ?1
        AND t.agent IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM thread_turns u WHERE u.thread_id = t.id AND u.ended_at IS NULL)""";

  private static final String BEGIN_SQL =
      """
      INSERT INTO thread_computers
          (thread_id, project, workspace, state, template_version, reason, shared, since, attempt,
           runner_id, keep_alive, pin_local)
      VALUES (?1, ?2, ?3, 'starting', ?4, NULL, ?5, ?6, 1, ?7, COALESCE(?8, 0), ?9)
      ON CONFLICT (thread_id) DO UPDATE SET
          project = excluded.project, workspace = excluded.workspace, state = 'starting',
          template_version = excluded.template_version, reason = NULL,
          ended_verb = NULL, ended_reason = NULL, shared = excluded.shared,
          since = excluded.since, attempt = thread_computers.attempt + 1, kept_told = NULL,
          runner_id = excluded.runner_id, changed_files = NULL,
          keep_alive = CASE WHEN ?8 IS NOT NULL THEN ?8
                            WHEN thread_computers.state = 'gone' THEN 0
                            ELSE thread_computers.keep_alive END,
          pin_local = CASE WHEN ?9 = 1 THEN 1
                           WHEN thread_computers.state = 'gone' THEN 0
                           WHEN excluded.runner_id IS NOT NULL THEN 0
                           ELSE thread_computers.pin_local END
      RETURNING attempt,
                CASE WHEN runner_id IS NULL THEN NULL
                     ELSE COALESCE(
                         (SELECT json_object('id', rn.id, 'name', rn.name, 'kind', rn.kind)
                          FROM runners rn WHERE rn.id = runner_id),
                         json_object('id', runner_id))
                END,
                keep_alive""";

  private static final String ROW_SQL =
      """
      SELECT h.project, h.workspace, h.state, h.template_version, h.since, h.shared,
             %s, t.owner_id, h.attempt, t.title, %s, h.changed_files, h.keep_alive, h.pin_local
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      %s
      WHERE h.thread_id = ?1"""
          .formatted(
              TemplateCurrent.COLUMN,
              TemplateCurrent.RUNNER_REF_SQL,
              TemplateCurrent.OF_A_COMPUTER);

  private static final String MOVE_SQL =
      """
      UPDATE thread_computers
      SET state = ?3, since = ?4, reason = ?5, ended_verb = NULL, ended_reason = NULL,
          template_version = COALESCE(?6, template_version),
          kept_told = CASE WHEN ?3 IN ('starting', 'running') THEN NULL ELSE kept_told END,
          runner_id = CASE WHEN ?3 = 'gone' THEN NULL ELSE runner_id END,
          changed_files = CASE WHEN ?3 = 'gone' THEN NULL ELSE changed_files END,
          keep_alive = CASE WHEN ?3 = 'gone' THEN 0 ELSE keep_alive END,
          pin_local = CASE WHEN ?3 = 'gone' THEN 0
                           WHEN ?3 = 'running' AND runner_id IS NULL THEN 1
                           ELSE pin_local END
      WHERE thread_id = ?1 AND state = ?2 AND (?7 IS NULL OR attempt = ?7)""";

  private static final String RECORD_ENDED_SQL =
      "UPDATE thread_computers SET ended_verb = ?2, ended_reason = ?3 WHERE thread_id = ?1";

  private static final String KEPT_TOLD_SQL =
      """
      UPDATE thread_computers SET kept_told = ?2
      WHERE thread_id = ?1 AND (kept_told IS NULL OR kept_told <> ?2)""";

  /**
   * Whether an agent's turn is open in any thread whose computer, but one gone, is workspace {@code
   * ?2} of project {@code ?1}: a thread's own, or one its owner's threads share.
   */
  private static final String TURN_IN_SQL =
      """
      SELECT 1 FROM thread_computers h
      JOIN thread_turns u ON u.thread_id = h.thread_id AND u.ended_at IS NULL
      WHERE h.project = ?1 AND h.workspace = ?2 AND h.state <> 'gone'
      LIMIT 1""";

  private static final String STARTING_SQL =
      "SELECT thread_id FROM thread_computers WHERE state = 'starting' ORDER BY thread_id";

  private static final String TENDED_SQL =
      """
      SELECT h.thread_id, t.owner_id,
             h.project, h.workspace, h.state, h.template_version, h.since, h.shared,
             %s,
             EXISTS (SELECT 1 FROM thread_turns u
                     WHERE u.thread_id = h.thread_id AND u.ended_at IS NULL),
             (SELECT MAX(u.ended_at) FROM thread_turns u WHERE u.thread_id = h.thread_id),
             k.stage, k.stage_at,
             %s,
             %s,
             h.keep_alive,
             r.done_at,
             EXISTS (SELECT 1 FROM routines dr
                     WHERE dr.thread_id = h.thread_id AND dr.enabled != 0),
             CASE WHEN EXISTS (SELECT 1 FROM routines dr
                               WHERE dr.thread_id = h.thread_id AND dr.enabled != 0)
                  THEN 0
                  ELSE EXISTS (SELECT 1 FROM routine_runs rr
                               JOIN routines nr ON nr.id = rr.routine_id
                               WHERE rr.thread_id = h.thread_id
                                 AND COALESCE(nr.thread_id, '') <> h.thread_id
                                 AND rr.trigger_source NOT LIKE 'mention:%%')
             END,
             CASE WHEN EXISTS (SELECT 1 FROM routines dr
                               WHERE dr.thread_id = h.thread_id AND dr.enabled != 0)
                  THEN 0
                  ELSE EXISTS (SELECT 1 FROM routine_runs ar
                               WHERE ar.thread_id = h.thread_id
                                 AND ar.status IN ('queued', 'running', 'waiting_approval'))
             END
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      %s
      LEFT JOIN thread_tasks k ON k.thread_id = h.thread_id
      LEFT JOIN thread_reads r ON r.thread_id = h.thread_id AND r.person_id = t.owner_id
      WHERE h.state IN ('running', 'stopped') AND (?1 IS NULL OR h.thread_id = ?1)
      ORDER BY h.thread_id"""
          .formatted(
              TemplateCurrent.COLUMN,
              MessagingAccess.OWNER_ACTS,
              TemplateCurrent.RUNNER_REF_SQL,
              TemplateCurrent.OF_A_COMPUTER);

  private static final String OF_A_PROJECT_SQL =
      """
      SELECT h.thread_id, h.project, h.workspace, h.state, h.template_version, h.since, h.shared,
             %s, t.channel_id, t.visibility, %s, %s, h.changed_files, h.keep_alive
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      %s
      WHERE h.project = ?1 AND h.shared = 0 AND h.state <> 'gone'
      ORDER BY h.thread_id"""
          .formatted(
              TemplateCurrent.COLUMN,
              MessagingAccess.RESTRICTED_PARTICIPANTS_SQL,
              TemplateCurrent.RUNNER_REF_SQL,
              TemplateCurrent.OF_A_COMPUTER);

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;
  private final ThreadMessages messages;
  private final InstantSource clock;

  public ComputerStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
    this.messages = new ThreadMessages(db, streamLog);
  }

  /**
   * Thread {@code threadId} as its owner {@code personId} reads it for its computer: a thread they
   * do not see is not found, and anyone else who sees it is refused in {@code notOwner}.
   */
  public Positioned<Owned> owned(String personId, String threadId, String notOwner) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    Strings.requireNonBlank(notOwner, "Refusal");
    return db.read(() -> new Positioned<>(owned(personId, threadId, notOwner, true), position()));
  }

  /**
   * Begins making or starting thread {@code threadId}'s computer for its owner {@code personId}:
   * once more the computer it has, unless it is gone, else a new one of its own, named the first of
   * {@code names} no other thread's computer of the project holds, a workspace of the project its
   * channel's Environment is. One {@link State#up up} already is left as it is, nothing written.
   * Refused while {@code cap} of the owner's other computers of their own are up, when every name
   * is held, and ({@link Changed}) when it would make a new one and the caller did not decide on
   * one ({@code mayMake} false): the computer went since the caller read it.
   */
  public Positioned<Begun> begin(
      String personId, String threadId, List<String> names, int cap, boolean mayMake) {
    return begin(personId, threadId, names, cap, mayMake, null);
  }

  /**
   * Begins making or starting thread {@code threadId}'s computer for its owner {@code personId},
   * optionally pinning a newly created computer to {@code requestedRunnerId}. When restarting an
   * existing stopped computer, requesting a different runner than the one already holding the
   * workspace is refused with {@code 409 Conflict}.
   */
  public Positioned<Begun> begin(
      String personId,
      String threadId,
      List<String> names,
      int cap,
      boolean mayMake,
      String requestedRunnerId) {
    return begin(personId, threadId, names, cap, mayMake, requestedRunnerId, null);
  }

  /**
   * Begins making or starting thread {@code threadId}'s computer for its owner {@code personId},
   * optionally pinning to {@code requestedRunnerId} ({@code "local"} targets local Incus with
   * {@code runner_id = NULL}) and optionally setting {@code keepAlive}.
   */
  public Positioned<Begun> begin(
      String personId,
      String threadId,
      List<String> names,
      int cap,
      boolean mayMake,
      String requestedRunnerId,
      Boolean keepAlive) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    if (names.isEmpty()) {
      throw new IllegalArgumentException("A computer needs a name.");
    }
    var storedRunnerId = "local".equals(requestedRunnerId) ? null : requestedRunnerId;
    var keepAliveParam = keepAlive == null ? null : (keepAlive ? 1 : 0);
    return db.transaction(
        () -> {
          var owned =
              owned(personId, threadId, "Only this thread's owner starts its computer.", false);
          var held = owned.computer();
          if (held != null && held.state().up()) {
            if (requestedRunnerId != null && !Objects.equals(storedRunnerId, owned.runnerId())) {
              throw new MessagingConflictException(
                  "This thread's computer is already assigned to another runner.",
                  "runner_id",
                  "Leave runner_id unset to keep the current host, or delete the sandbox first.");
            }
            if (keepAlive != null && held.keepAlive() != keepAlive) {
              db.execute(
                  "UPDATE thread_computers SET keep_alive = ?2"
                      + " WHERE thread_id = ?1 AND state <> 'gone'",
                  threadId,
                  keepAliveParam);
              var updated =
                  db.queryOne(ROW_SQL, ComputerStore::mapRowComputer, threadId).orElseThrow();
              tell(threadId, updated, clock.instant());
              return new Positioned<>(new Begun(updated, false, 0L), position());
            }
            return new Positioned<>(new Begun(held, false, 0L), position());
          }
          var again = held != null && held.present();
          if (!again && !mayMake) {
            throw new Changed();
          }
          if (again
              && requestedRunnerId != null
              && !Objects.equals(storedRunnerId, owned.runnerId())) {
            throw new MessagingConflictException(
                "This thread's computer already lives on another runner; delete it first to move"
                    + " it.",
                "runner_id",
                "Leave runner_id unset to start it on its current host, or delete the sandbox"
                    + " first.");
          }
          var project = again ? held.project() : owned.project();
          if (project == null) {
            throw new Changed();
          }
          var shared = again && held.shared();
          if (!shared) {
            requireUnder(owned.ownerId(), threadId, cap);
          }
          var name = again ? held.workspace() : free(threadId, project, names);
          var now = clock.instant();
          var version = again ? held.templateVersion() : null;
          var current = again ? held.templateCurrent() : owned.templateCurrent();
          var runnerId = again ? owned.runnerId() : storedRunnerId;
          var pinLocal =
              "local".equals(requestedRunnerId) || (again && owned.runnerId() == null) ? 1 : 0;
          record BegunRow(long attempt, String runnerJson, boolean keepAlive) {}
          var begunRow =
              db.queryOne(
                      BEGIN_SQL,
                      row -> new BegunRow(row.integer(0), row.text(1), row.integer(2) != 0),
                      threadId,
                      project,
                      name,
                      version,
                      shared ? 1 : 0,
                      now,
                      runnerId,
                      keepAliveParam,
                      pinLocal)
                  .orElseThrow();
          var computer =
              TemplateCurrent.withRunnerJson(
                  new ThreadStore.Computer(
                      project,
                      name,
                      State.STARTING,
                      version,
                      now,
                      shared,
                      current,
                      null,
                      null,
                      null,
                      0,
                      begunRow.keepAlive()),
                  begunRow.runnerJson());
          tell(threadId, computer, now);
          CountsChanged.announceForComputerChange(db, streamLog, threadId, now);
          return new Positioned<>(new Begun(computer, true, begunRow.attempt()), position());
        });
  }

  /**
   * Toggles {@code keep_alive} on {@code threadId}'s present sandbox for its owner {@code
   * personId}, emitting {@code computer.changed} only when the value actually changes.
   */
  public Positioned<Owned> setKeepAlive(String personId, String threadId, boolean keepAlive) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.transaction(
        () -> {
          var owned =
              owned(personId, threadId, "Only this thread's owner changes its computer.", true);
          var held = owned.computer();
          if (held == null || !held.present()) {
            throw new MessagingConflictException(
                "This thread has no computer yet: Start computer creates one.");
          }
          var flag = keepAlive ? 1 : 0;
          db.execute(
              "UPDATE thread_computers SET keep_alive = ?2"
                  + " WHERE thread_id = ?1 AND state <> 'gone' AND keep_alive <> ?2",
              threadId,
              flag);
          var updated = held;
          if (db.changes() > 0) {
            updated = db.queryOne(ROW_SQL, ComputerStore::mapRowComputer, threadId).orElseThrow();
            tell(threadId, updated, clock.instant());
          }
          return new Positioned<>(
              new Owned(
                  owned.threadId(),
                  owned.project(),
                  owned.templateCurrent(),
                  owned.ownerId(),
                  updated,
                  owned.reason(),
                  owned.ended(),
                  owned.runnerId(),
                  owned.fromChannel()),
              position());
        });
  }

  /**
   * The threads of person {@code ownerId} whose agent may have messages waiting for a computer: an
   * agent, and no turn open. What to wake when one of their computers stops counting to their cap.
   */
  public List<String> waitingOf(String ownerId) {
    MessagingLimits.requirePersonId(ownerId, "Person id");
    return db.read(() -> db.query(WAITING_OF_SQL, row -> row.text(0), ownerId));
  }

  /** Thread {@code threadId}'s make or start under way, while its computer is starting. */
  public Optional<Job> job(String threadId) {
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () ->
            db.queryOne(
                    ROW_SQL,
                    row ->
                        new Job(
                            threadId,
                            row.text(7),
                            row.text(9),
                            mapRowComputer(row),
                            row.integer(8),
                            row.integer(13) != 0),
                    threadId)
                .filter(job -> job.computer().state() == State.STARTING));
  }

  /** The threads whose computer is starting: what a restart finds under way and resumes. */
  public List<String> starting() {
    return db.read(() -> db.query(STARTING_SQL, row -> row.text(0)));
  }

  /** Every running or stopped computer, as the lifecycle decides it ({@link Tended}). */
  public List<Tended> tended() {
    return db.read(() -> db.query(TENDED_SQL, ComputerStore::mapTended, (Object) null));
  }

  /**
   * Thread {@code threadId}'s computer as {@link #tended()} reads it, while it runs or is stopped.
   */
  public Optional<Tended> tended(String threadId) {
    MessagingLimits.requireThreadId(threadId);
    return db.read(() -> db.queryOne(TENDED_SQL, ComputerStore::mapTended, threadId));
  }

  /**
   * Make or start {@code attempt} of thread {@code threadId}'s computer is done: it runs, a clone
   * of {@code templateVersion} (null keeps the version it had). False, writing nothing, when it is
   * no longer that attempt's to end.
   */
  public boolean ran(String threadId, long attempt, String templateVersion) {
    return move(threadId, State.STARTING, State.RUNNING, attempt, null, templateVersion, null);
  }

  /**
   * Make or start {@code attempt} of thread {@code threadId}'s computer failed for {@code reason},
   * which only its owner is told: Sail says {@code note} in the thread (null for nothing, as when
   * it failed so before), then the computer is told {@code failed}. False, writing nothing, when it
   * is no longer that attempt's to end.
   */
  public boolean failed(String threadId, long attempt, String reason, String note) {
    Strings.requireNonBlank(reason, "Reason");
    return move(threadId, State.STARTING, State.FAILED, attempt, reason, null, note);
  }

  /**
   * Sail says {@code note} in thread {@code threadId}, whose computer is kept, once for the
   * retirement mark {@code mark} (board task stage time, owner-done reference time, or stopped
   * reference time): recorded with the note in one transaction, so a look again, or a restart,
   * never says it twice, while a start of the computer, or a new retirement episode, lets the next
   * keep be said. False, saying nothing, when it was already said for {@code mark}.
   */
  public boolean keptTold(String threadId, Instant mark, String note) {
    MessagingLimits.requireThreadId(threadId);
    Objects.requireNonNull(mark, "mark");
    Strings.requireNonBlank(note, "Note");
    return db.transaction(
        () -> {
          db.execute(KEPT_TOLD_SQL, threadId, mark.toEpochMilli());
          if (db.changes() == 0) {
            return false;
          }
          messages.note(threadId, Actor.SYSTEM_HANDLE, note);
          return true;
        });
  }

  /**
   * Whether an agent's turn is open in a computer that is workspace {@code workspace} of {@code
   * project}, whichever thread's: what stopping it would cut short.
   */
  public boolean turnIn(String project, String workspace) {
    Strings.requireNonBlank(project, "Project");
    Strings.requireNonBlank(workspace, "Workspace");
    return db.read(() -> db.queryOne(TURN_IN_SQL, row -> row.integer(0), project, workspace))
        .isPresent();
  }

  /**
   * Thread {@code threadId}'s computer told again as it stands ({@code computer.changed}), nothing
   * changed: records why ({@code ended}) for the owner's read until the computer next changes
   * state, and emits the shared event (which carries no reason). Nothing is told of one it never
   * had.
   */
  public void told(String threadId, ComputerEnd ended) {
    MessagingLimits.requireThreadId(threadId);
    Objects.requireNonNull(ended, "ended");
    var stored = MessagingLimits.truncateChars(ended.reason(), MessagingLimits.AGENT_TEXT_MAX);
    db.transaction(
        () -> {
          db.execute(RECORD_ENDED_SQL, threadId, ended.verb().wire(), stored);
          db.queryOne(ROW_SQL, ComputerStore::mapRowComputer, threadId)
              .ifPresent(computer -> tell(threadId, computer, clock.instant()));
        });
  }

  /**
   * Thread {@code threadId}'s computer was seen, or made, {@code to} while it was {@code from}: a
   * stop, a start outside the server, a delete. False, writing nothing, when it is not {@code from}
   * now.
   */
  public boolean moved(String threadId, State from, State to) {
    Objects.requireNonNull(from, "from");
    Objects.requireNonNull(to, "to");
    return move(threadId, from, to, null, null, null, null);
  }

  private boolean move(
      String threadId,
      State from,
      State to,
      Long attempt,
      String reason,
      String templateVersion,
      String note) {
    MessagingLimits.requireThreadId(threadId);
    return db.transaction(
        () -> {
          var now = clock.instant();
          db.execute(
              MOVE_SQL,
              threadId,
              from.wire(),
              to.wire(),
              now,
              reason == null
                  ? null
                  : MessagingLimits.truncateChars(reason, MessagingLimits.AGENT_TEXT_MAX),
              templateVersion,
              attempt);
          if (db.changes() == 0) {
            return false;
          }
          var deletedCheckpoints = false;
          if (to == State.GONE) {
            db.execute("DELETE FROM thread_checkpoints WHERE thread_id = ?1", threadId);
            deletedCheckpoints = db.changes() > 0;
            db.execute("DELETE FROM terminal_session_titles WHERE thread_id = ?1", threadId);
          }
          var flippedViewers =
              note != null
                  ? CountsChanged.readViewersOfRootThread(db, threadId, "")
                  : List.<String>of();
          if (note != null) {
            var boundedNote = MessagingLimits.truncateChars(note, MessagingLimits.AGENT_TEXT_MAX);
            MessageWrite.noteInTx(
                db, streamLog, threadId, Actor.SYSTEM_HANDLE, boundedNote, null, now, null, false);
          }
          var computer =
              db.queryOne(ROW_SQL, ComputerStore::mapRowComputer, threadId).orElseThrow();
          tell(threadId, computer, now);
          if (deletedCheckpoints) {
            db.queryOne("SELECT owner_id FROM threads WHERE id = ?1", row -> row.text(0), threadId)
                .ifPresent(
                    ownerId -> CheckpointStore.announceChanged(streamLog, threadId, ownerId, now));
          }
          if (from.up() != to.up()) {
            CountsChanged.announceForComputerChangeAndPeople(
                db, streamLog, threadId, flippedViewers, now);
          } else if (!flippedViewers.isEmpty()) {
            CountsChanged.announceForPeople(db, streamLog, flippedViewers, now);
          }
          return true;
        });
  }

  private Owned owned(String personId, String threadId, String notOwner, boolean withReason) {
    var thread = access.requireThread(personId, threadId);
    if (!thread.ownerId().equals(personId)) {
      throw new MessagingRefusedException(notOwner);
    }
    var found =
        db.queryOne(
                FOUND_SQL,
                row ->
                    new Found(
                        row.text(0),
                        row.text(1),
                        row.text(2),
                        row.text(3),
                        row.text(4),
                        row.text(5),
                        row.integer(6) != 0),
                threadId)
            .orElseThrow(MessagingNotFoundException::thread);
    var computer = thread.computer();
    var failed = computer != null && computer.state() == State.FAILED;
    return new Owned(
        threadId,
        found.project(),
        found.current(),
        thread.ownerId(),
        computer,
        withReason && failed ? found.reason() : null,
        withReason ? found.ended() : null,
        found.runnerId(),
        found.fromChannel());
  }

  private void requireUnder(String ownerId, String threadId, int cap) {
    var up = db.queryOne(UP_SQL, row -> row.integer(0), ownerId, threadId).orElse(0L);
    if (up >= cap) {
      throw new OverCap(
          up, db.query(UP_TITLES_SQL, row -> row.text(0), ownerId, threadId, OverCap.NAMED));
    }
  }

  private String free(String threadId, String project, List<String> names) {
    for (var name : names) {
      if (db.queryOne(NAME_TAKEN_SQL, row -> row.integer(0), project, name, threadId).isEmpty()) {
        return name;
      }
    }
    throw new NameTaken(names.getLast());
  }

  private void tell(String threadId, ThreadStore.Computer computer, Instant at) {
    var audience =
        db.queryOne(
                MessagingAccess.THREAD_AUDIENCE_SQL, row -> audience(row, 0, threadId), threadId)
            .orElseThrow();
    streamLog.append(
        audience,
        StreamLog.EventType.COMPUTER_CHANGED,
        MessagingObjects.computerObject(computer),
        at);
  }

  /**
   * Updates the cached changed-files count since the last checkpoint on {@code threadId}'s present
   * computer (N5), emitting {@code computer.changed} only when the value actually moves (never
   * touching {@code last_seq} or {@code activity}).
   */
  public boolean setChangedFiles(String threadId, Integer changedFiles) {
    MessagingLimits.requireThreadId(threadId);
    var normalized = changedFiles == null ? null : Math.max(0, changedFiles);
    var now = clock.instant();
    return db.transaction(
        () -> {
          db.execute(
              "UPDATE thread_computers SET changed_files = ?2"
                  + " WHERE thread_id = ?1 AND state <> 'gone' AND changed_files IS NOT ?2",
              threadId,
              normalized);
          if (db.changes() == 0) {
            return false;
          }
          db.queryOne(ROW_SQL, ComputerStore::mapRowComputer, threadId)
              .ifPresent(computer -> tell(threadId, computer, now));
          return true;
        });
  }

  /**
   * Template {@code project}'s current version moved: tells every non-gone computer cloned from it
   * across all channels in one query.
   */
  static void templateMovedForProject(Sqlite db, StreamLog streamLog, String project, Instant at) {
    record Moved(StreamLog.Audience audience, ThreadStore.Computer computer) {}
    db.query(
            OF_A_PROJECT_SQL,
            row ->
                new Moved(
                    audience(row, 8, row.text(0)),
                    withChangedFiles(
                            TemplateCurrent.withRunnerJson(
                                ThreadStore.Computer.map(row, 1), row.text(11)),
                            row,
                            12)
                        .withKeepAlive(row.integer(13) != 0)),
            project)
        .forEach(
            moved ->
                streamLog.append(
                    moved.audience(),
                    StreamLog.EventType.COMPUTER_CHANGED,
                    MessagingObjects.computerObject(moved.computer()),
                    at));
  }

  /**
   * Who reads thread {@code threadId}, from its channel, visibility and a restricted one's
   * participants at columns {@code first} on.
   */
  private static StreamLog.Audience audience(Sqlite.Row row, int first, String threadId) {
    return StreamLog.Audience.thread(
        row.text(first),
        threadId,
        ThreadStore.Visibility.RESTRICTED.wire().equals(row.text(first + 1))
            ? MessagingAccess.parseParticipants(row.text(first + 2))
            : null);
  }

  private long position() {
    return streamLog.position();
  }

  private static ThreadStore.Computer mapRowComputer(Sqlite.Row row) {
    var base =
        withChangedFiles(
            TemplateCurrent.withRunnerJson(ThreadStore.Computer.map(row, 0), row.text(10)),
            row,
            11);
    return base == null ? null : base.withKeepAlive(row.integer(12) != 0);
  }

  private static ThreadStore.Computer withChangedFiles(
      ThreadStore.Computer base, Sqlite.Row row, int col) {
    return base == null || row.isNull(col) ? base : base.withChangedFiles((int) row.integer(col));
  }

  private static Tended mapTended(Sqlite.Row row) {
    var computer = TemplateCurrent.withRunnerJson(ThreadStore.Computer.map(row, 2), row.text(14));
    return new Tended(
        row.text(0),
        row.text(1),
        computer == null ? null : computer.withKeepAlive(row.integer(15) != 0),
        row.integer(9) != 0,
        row.isNull(10) ? null : row.instant(10),
        row.isNull(11) ? null : Task.Stage.of(row.text(11)).orElseThrow(),
        row.isNull(12) ? null : row.instant(12),
        row.integer(13) != 0,
        row.isNull(16) ? null : row.instant(16),
        row.integer(17) != 0,
        row.integer(18) != 0,
        row.integer(19) != 0);
  }
}
