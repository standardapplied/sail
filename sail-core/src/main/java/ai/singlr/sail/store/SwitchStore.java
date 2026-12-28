/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;

/**
 * What the switch to channels has done (V8, rules 6 to 13), recorded beside what it wrote, so the
 * server's pass that makes it is idempotent: each project becomes a channel once ({@code
 * switched_projects}), each workspace its owner's private thread once ({@code
 * switched_workspaces}), and once the pass found nothing left to do it is settled ({@code
 * switch_settled}). Each step is one {@code BEGIN IMMEDIATE} transaction that writes the channel or
 * the thread, its events and its record together, so a restart between two steps, or a second pass,
 * never makes a second channel or thread. Nothing here reads Incus or deletes anything.
 */
public final class SwitchStore {

  /** Now, in the milliseconds every instant here is stored in. */
  private static final String NOW = "CAST(unixepoch('now', 'subsec') * 1000 AS INTEGER)";

  /**
   * What the switch converts, recorded as the database crosses into this release: the time it
   * crossed, and the projects catalogued then, each by its name and when the catalog made it, so a
   * project destroyed and made again under its name is not the one that crossed (a rename moves its
   * record: {@link #RENAMED}). A workspace made since, or a project, is none of the switch's. A
   * database made fresh at this release crosses holding no project, so it is settled at once with
   * nothing to convert; one walked from 0.82.8 holding none is settled too, since a workspace is
   * only ever converted into its project's channel.
   */
  public static final List<String> CROSSING =
      List.of(
          "INSERT INTO switch_crossing (id, at) VALUES (1, " + NOW + ")",
          "INSERT INTO switch_projects (project, created_at) SELECT name, created_at FROM projects",
          "INSERT INTO switch_settled (id, at) SELECT 1, "
              + NOW
              + " WHERE NOT EXISTS (SELECT 1 FROM switch_projects)");

  /**
   * Migration 1021: where the switch records what it converts ({@link #CROSSING}) and what it did.
   * A record names a channel or a thread by id with no reference to it, so a channel or thread
   * deleted later is never made again.
   */
  public static final List<String> MIGRATION =
      Stream.concat(
              Stream.of(
                  """
          CREATE TABLE switch_crossing (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              at INTEGER NOT NULL
          )""",
                  """
          CREATE TABLE switch_projects (
              project TEXT PRIMARY KEY,
              created_at INTEGER NOT NULL
          ) WITHOUT ROWID""",
                  """
          CREATE TABLE switched_projects (
              project TEXT PRIMARY KEY,
              channel_id TEXT NOT NULL,
              at INTEGER NOT NULL
          ) WITHOUT ROWID""",
                  """
          CREATE TABLE switched_workspaces (
              project TEXT NOT NULL,
              workspace TEXT NOT NULL,
              owner_id TEXT NOT NULL,
              thread_id TEXT NOT NULL,
              at INTEGER NOT NULL,
              PRIMARY KEY (project, workspace)
          ) WITHOUT ROWID""",
                  """
          CREATE TABLE switch_settled (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              at INTEGER NOT NULL
          )"""),
              CROSSING.stream())
          .toList();

  /** How a project came to be a channel, or why it is not one yet. */
  public enum Way {
    /** It was a channel's Environment before the switch: the channel it has. */
    HELD,
    /** A channel of its name was left unlinked by migration 1019, and is linked now (rule 6). */
    LINKED,
    /** A channel was made for it. */
    MADE,
    /** The switch made it a channel before: nothing was written. */
    SWITCHED,
    /** Every name it was offered is another channel's: nothing was written. */
    NO_NAME,
    /** The person it was to be made by is not active now: nothing was written. */
    NO_CREATOR
  }

  /**
   * Project {@code project} as a channel: {@code channelId} named {@code name} (both null unless
   * the project is one), how ({@code way}), how many people joined it now ({@code joined}) and how
   * many could not, the channel full ({@code unjoined}).
   */
  public record Channeled(
      String project, Way way, String channelId, String name, int joined, int unjoined) {

    /** Whether the project is a channel now. */
    public boolean channel() {
      return channelId != null;
    }
  }

  /**
   * Workspace {@code workspace} of {@code project}, {@code ownerId}'s, to become its owner's
   * private thread titled {@code title}, whose first message is Sail's {@code note}, its computer
   * the workspace in {@code state}, as Incus said it.
   */
  public record Conversion(
      String project,
      String workspace,
      String ownerId,
      String title,
      String note,
      ComputerStore.State state) {

    public Conversion {
      Strings.requireNonBlank(project, "Project");
      Strings.requireNonBlank(workspace, "Workspace");
      MessagingLimits.requirePersonId(ownerId, "Owner id");
      Strings.requireNonBlank(note, "Note");
      Objects.requireNonNull(state, "state");
    }
  }

  /** What a conversion did. */
  public enum Outcome {
    /** The thread was made ({@code threadId}). */
    MADE,
    /** The switch made its thread before ({@code threadId}): nothing was written. */
    SWITCHED,
    /** Its project is not a channel yet: nothing was written. */
    NO_CHANNEL,
    /** Its owner is not an active member of its project's channel: nothing was written. */
    NOT_A_MEMBER
  }

  /** What a conversion did, and the thread it made or made before (null otherwise). */
  public record Converted(Outcome outcome, String threadId) {}

  /**
   * When a box's database crossed into this release ({@code at}), and the projects catalogued then:
   * the only ones the switch converts, with the workspaces Incus made before {@code at}.
   */
  public record Crossing(Instant at, Map<String, Instant> projects) {
    public Crossing {
      Objects.requireNonNull(at, "at");
      projects = Map.copyOf(projects);
    }

    /** Whether catalogued project {@code name}, made at {@code createdAt}, is one that crossed. */
    public boolean holds(String name, Instant createdAt) {
      return createdAt != null && createdAt.equals(projects.get(name));
    }
  }

  /**
   * What a rename of project {@code ?1} to {@code ?2} moves of the switch's records, in the
   * rename's transaction, once the catalog holds the renamed row: the project that crossed stays
   * the one that crossed under its new name, with the time the catalog made the new row, and what
   * the switch did for it stays done. A record of a project of the new name that was destroyed
   * before is replaced.
   */
  public static final List<String> RENAMED =
      List.of(
          "UPDATE OR REPLACE switch_projects SET project = ?2,"
              + " created_at = (SELECT created_at FROM projects WHERE name = ?2)"
              + " WHERE project = ?1",
          "UPDATE OR REPLACE switched_projects SET project = ?2 WHERE project = ?1",
          "UPDATE OR REPLACE switched_workspaces SET project = ?2 WHERE project = ?1");

  private Map<String, Instant> projects() {
    var crossed = new LinkedHashMap<String, Instant>();
    db.query(
            "SELECT project, created_at FROM switch_projects",
            row -> Map.entry(row.text(0), row.instant(1)))
        .forEach(entry -> crossed.put(entry.getKey(), entry.getValue()));
    return crossed;
  }

  /** A workspace the switch made a thread of. */
  public record Switched(String project, String workspace) {}

  /**
   * The channel {@code channelId} the switch made a project, named {@code name}: null once that
   * channel is gone.
   */
  public record Recorded(String channelId, String name) {}

  private record Named(String id, String name) {}

  private record Namesake(String id, String project) {}

  private static final String RECORDED_CHANNEL_SQL =
      """
      SELECT s.channel_id, c.name FROM switched_projects s
      LEFT JOIN channels c ON c.id = s.channel_id
      WHERE s.project = ?1""";

  private static final String LINKED_SQL =
      """
      SELECT c.id, c.name FROM channel_environments e
      JOIN channels c ON c.id = e.channel_id
      WHERE e.project = ?1""";

  private static final String NAMESAKE_SQL =
      """
      SELECT c.id, e.project FROM channels c
      LEFT JOIN channel_environments e ON e.channel_id = c.id
      WHERE c.name = ?1""";

  private static final String LINK_SQL =
      "INSERT INTO channel_environments (channel_id, project) VALUES (?1, ?2)";

  private static final String MEMBER_SQL =
      """
      SELECT 1 FROM channel_members m JOIN fdes f ON f.id = m.member_id
      WHERE m.channel_id = ?1 AND m.member_id = ?2 AND m.left_at IS NULL
        AND f.status = 'active'""";

  private static final String COMPUTER_SQL =
      """
      INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)
      VALUES (?1, ?2, ?3, ?4, 1, ?5)""";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final InstantSource clock;

  public SwitchStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Whether the switch is done: a pass found nothing left to do twice in a row. */
  public boolean settled() {
    return db.read(
        () -> db.queryOne("SELECT 1 FROM switch_settled", row -> row.integer(0)).isPresent());
  }

  /** Records the switch done; done again, it changes nothing. */
  public void settle() {
    db.transaction(
        () ->
            db.execute(
                "INSERT INTO switch_settled (id, at) VALUES (1, ?1) ON CONFLICT (id) DO NOTHING",
                clock.instant()));
  }

  /**
   * When the database crossed into this release, and the projects catalogued then: what the switch
   * converts. Empty on a database that never crossed (a test's).
   */
  public Optional<Crossing> crossing() {
    return db.read(
        () ->
            db.queryOne("SELECT at FROM switch_crossing", row -> row.instant(0))
                .map(at -> new Crossing(at, projects())));
  }

  /** The projects the switch made channels of, each with its channel. */
  public Map<String, Recorded> switchedProjects() {
    return db.read(
        () ->
            db
                .query(
                    "SELECT s.project, s.channel_id, c.name FROM switched_projects s"
                        + " LEFT JOIN channels c ON c.id = s.channel_id",
                    row -> Map.entry(row.text(0), new Recorded(row.text(1), row.text(2))))
                .stream()
                .collect(Collectors.toUnmodifiableMap(Map.Entry::getKey, Map.Entry::getValue)));
  }

  /** The workspaces the switch made threads of. */
  public Set<Switched> switchedWorkspaces() {
    return db.read(
        () ->
            db
                .query(
                    "SELECT project, workspace FROM switched_workspaces",
                    row -> new Switched(row.text(0), row.text(1)))
                .stream()
                .collect(Collectors.toUnmodifiableSet()));
  }

  /**
   * Makes project {@code project} a channel, in one transaction (rule 6): the channel whose
   * Environment it is already; else a channel of its own name that migration 1019 left unlinked
   * ({@code names}' first, when it is the project's name), linked now; else a new one, named the
   * first of {@code names} no channel holds, made by {@code creatorId} (rule 8). Every one of
   * {@code memberIds} who is active then and not a member already joins it (rule 7), as far as the
   * channel holds members. Recorded with it, so done again it writes nothing.
   */
  public Channeled channel(
      String project, List<String> names, String creatorId, List<String> memberIds) {
    Strings.requireNonBlank(project, "Project");
    if (names.isEmpty()) {
      throw new IllegalArgumentException("A channel needs a name.");
    }
    return db.transaction(
        () -> {
          var recorded =
              db.queryOne(
                  RECORDED_CHANNEL_SQL, row -> new Named(row.text(0), row.text(1)), project);
          if (recorded.isPresent()) {
            return new Channeled(
                project, Way.SWITCHED, recorded.get().id(), recorded.get().name(), 0, 0);
          }
          var held =
              db.queryOne(LINKED_SQL, row -> new Named(row.text(0), row.text(1)), project)
                  .map(named -> new Channeled(project, Way.HELD, named.id(), named.name(), 0, 0))
                  .orElseGet(() -> found(project, names, creatorId));
          if (!held.channel()) {
            return held;
          }
          record ChannelProps(String defaultAgent, boolean agentsPaused) {}
          var props =
              db.queryOne(
                      "SELECT default_agent, agents_paused FROM channels WHERE id = ?1",
                      row -> new ChannelProps(row.text(0), row.integer(1) != 0),
                      held.channelId())
                  .orElse(new ChannelProps(null, false));
          var joined = 0;
          var unjoined = 0;
          var now = clock.instant();
          for (var memberId : memberIds) {
            var person = activePerson(memberId);
            if (person.isEmpty()) {
              continue;
            }
            try {
              if (ChannelMembership.admit(
                      db,
                      streamLog,
                      held.channelId(),
                      held.name(),
                      props.agentsPaused(),
                      props.defaultAgent(),
                      person.get(),
                      now)
                  .created()) {
                joined++;
              }
            } catch (IllegalArgumentException full) {
              unjoined++;
            }
          }
          db.execute(
              "INSERT INTO switched_projects (project, channel_id, at) VALUES (?1, ?2, ?3)",
              project,
              held.channelId(),
              now);
          return new Channeled(
              project, held.way(), held.channelId(), held.name(), joined, unjoined);
        });
  }

  /** Person {@code personId} as the roster names them, while they are active; empty otherwise. */
  private Optional<ChannelStore.Person> activePerson(String personId) {
    return db.queryOne(ChannelStore.ACTIVE_PERSON_SQL, ChannelStore::mapPerson, personId);
  }

  /** The channel {@code project} links to or is made as, in the caller's transaction. */
  private Channeled found(String project, List<String> names, String creatorId) {
    for (var name : names) {
      var namesake = db.queryOne(NAMESAKE_SQL, row -> new Namesake(row.text(0), row.text(1)), name);
      if (namesake.isEmpty()) {
        var creator = activePerson(creatorId);
        if (creator.isEmpty()) {
          return new Channeled(project, Way.NO_CREATOR, null, null, 0, 0);
        }
        var made =
            ChannelMembership.open(
                db,
                streamLog,
                creator.get(),
                Ids.named("switch:" + project).toString(),
                MessagingLimits.requireChannelName(name),
                null,
                clock.instant());
        db.execute(LINK_SQL, made.id(), project);
        return new Channeled(project, Way.MADE, made.id(), name, 0, 0);
      }
      if (name.equals(project) && namesake.get().project() == null) {
        db.execute(LINK_SQL, namesake.get().id(), project);
        return new Channeled(project, Way.LINKED, namesake.get().id(), name, 0, 0);
      }
    }
    return new Channeled(project, Way.NO_NAME, null, null, 0, 0);
  }

  /**
   * Why {@code conversion} would write nothing now: made before, its project no channel the switch
   * made, or its owner no active member of that channel; empty when it would make the thread.
   */
  public Optional<Outcome> refusal(Conversion conversion) {
    Objects.requireNonNull(conversion, "conversion");
    return db.read(() -> checked(conversion).refused().map(Converted::outcome));
  }

  /**
   * Makes {@code conversion}'s workspace its owner's private thread in its project's channel, in
   * one transaction (rules 9 to 12): restricted, its owner the only participant, Sail's note its
   * first message, and the workspace its computer, shared ({@code shared = 1}: never stopped or
   * deleted by the lifecycle, counted in no cap). Recorded with it, so done again it writes
   * nothing. Refused, writing nothing, as {@link #refusal} says.
   */
  public Converted convert(Conversion conversion) {
    Objects.requireNonNull(conversion, "conversion");
    return db.transaction(
        () -> {
          var checked = checked(conversion);
          if (checked.refused().isPresent()) {
            return checked.refused().get();
          }
          var now = clock.instant();
          var thread =
              ThreadCreation.openPrivate(
                  db,
                  streamLog,
                  conversion.ownerId(),
                  checked.channelId(),
                  conversion.title(),
                  conversion.note(),
                  new ThreadStore.Computer(
                      conversion.project(),
                      conversion.workspace(),
                      conversion.state(),
                      null,
                      now,
                      true,
                      null,
                      null,
                      null,
                      null,
                      0,
                      false),
                  now);
          db.execute(
              COMPUTER_SQL,
              thread.id(),
              conversion.project(),
              conversion.workspace(),
              conversion.state().wire(),
              now);
          db.execute(
              "INSERT INTO switched_workspaces (project, workspace, owner_id, thread_id, at)"
                  + " VALUES (?1, ?2, ?3, ?4, ?5)",
              conversion.project(),
              conversion.workspace(),
              conversion.ownerId(),
              thread.id(),
              now);
          if (conversion.state().up()) {
            CountsChanged.announceForComputerChange(db, streamLog, thread.id(), now);
          }
          return new Converted(Outcome.MADE, thread.id());
        });
  }

  /** Why a conversion writes nothing, if it does not; else the channel its thread is made in. */
  private record Checked(Optional<Converted> refused, String channelId) {}

  private Checked checked(Conversion conversion) {
    var recorded =
        db.queryOne(
            "SELECT thread_id FROM switched_workspaces WHERE project = ?1 AND workspace = ?2",
            row -> row.text(0),
            conversion.project(),
            conversion.workspace());
    if (recorded.isPresent()) {
      return new Checked(Optional.of(new Converted(Outcome.SWITCHED, recorded.get())), null);
    }
    var channel =
        db.queryOne(
            "SELECT e.channel_id FROM switched_projects s"
                + " JOIN channel_environments e ON e.project = s.project"
                + " WHERE s.project = ?1",
            row -> row.text(0),
            conversion.project());
    if (channel.isEmpty()) {
      return new Checked(Optional.of(new Converted(Outcome.NO_CHANNEL, null)), null);
    }
    if (db.queryOne(MEMBER_SQL, row -> row.integer(0), channel.get(), conversion.ownerId())
        .isEmpty()) {
      return new Checked(Optional.of(new Converted(Outcome.NOT_A_MEMBER, null)), null);
    }
    return new Checked(Optional.empty(), channel.get());
  }
}
