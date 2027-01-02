/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Repo;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.identity.Actor;
import java.time.Instant;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * A channel's Environment (V5a1): the project each channel's Environment is ({@code
 * channel_environments}, rule 4), read by every member who has not left (rule 28) and changed by a
 * member who may configure projects (rule 1), and the fingerprint of the environment last told to
 * the channel ({@code shown}), so each real change is told once by {@code environment.changed},
 * whichever door, build or pass sees it, and with each telling the current version of its template
 * ({@link TemplateCurrent}), which a thread's computer is told beside. What the box knows beside
 * the definition (the template as Incus last said it, a size on its way to the workspaces) comes
 * from the caller's {@link Facts}, read from memory: nothing here waits on Incus.
 */
public final class EnvironmentStore {

  /**
   * Migration 1019: the link, and every channel linked to the catalogued project of its name, the
   * one place a channel's project is found by name equality (rule 4), but only where the channel's
   * creator could configure that project then: an active person whose role is admin, or member with
   * every project in scope or a grant of it. That is {@code Access.decide(CONFIGURE)} on the
   * project as the roster says it ({@code Policy}: CONFIGURE is a member's and an admin's, never a
   * viewer's; the audience is the person's scope, {@code fdes.scope} and {@code project_grants}; an
   * admin is never scoped). Anyone else could name a channel like a project before V5, and
   * membership is now the grant: such a channel is left not set up for someone who may to link.
   */
  public static final List<String> MIGRATION =
      List.of(
          """
          CREATE TABLE channel_environments (
              channel_id TEXT PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
              project TEXT NOT NULL UNIQUE,
              shown TEXT,
              shown_seq INTEGER NOT NULL DEFAULT 0
          ) WITHOUT ROWID""",
          """
          INSERT INTO channel_environments (channel_id, project)
          SELECT c.id, c.name
          FROM channels c
          JOIN projects p ON p.name = c.name
          JOIN fdes f ON f.id = c.created_by
          WHERE f.status = 'active'
            AND (f.role = 'admin'
                 OR (f.role = 'member'
                     AND (f.scope = 'all'
                          OR EXISTS (SELECT 1 FROM project_grants g
                                     WHERE g.fde_id = f.id AND g.project = c.name))))""");

  private static final String NOT_YOURS =
      "Only people who may configure projects change a channel's Environment.";

  /** What a template is, for a person (the wire's {@code template.state}). */
  public enum State {
    READY,
    MISSING,
    BUILDING,
    FAILED,
    /** The box has no container engine to read, or it did not answer: it builds no templates. */
    UNAVAILABLE;

    public String wire() {
      return name().toLowerCase(Locale.ROOT);
    }
  }

  /**
   * A template build, running or ended: who started it ({@code by}, a handle) and when, its step of
   * its steps by name, and once it ended when and, when it failed, why and what to do ({@code
   * remedy} as its parts). {@code groups} are the groups its steps are shown in (rule 21), in its
   * order.
   */
  public record Build(
      String by,
      Instant startedAt,
      int step,
      int steps,
      List<String> stepNames,
      List<Group> groups,
      Instant endedAt,
      String reason,
      List<Map<String, Object>> remedy) {

    public Build {
      stepNames = List.copyOf(stepNames);
      groups = List.copyOf(groups);
      remedy = remedy == null ? null : List.copyOf(remedy);
    }
  }

  /** A group of a build's steps: its name as the wire says it, and the first step it holds. */
  public record Group(String name, int firstStep) {}

  /**
   * A project's template as the box last read it: its state, the version workspaces are created
   * from, whether that version was built from the definition as it is now ({@code stale} when not),
   * the hand-saved facts ({@code savedBy} a handle), whether its instance runs now (what an open
   * edit is {@code stopped} without), and the last build. Each but {@code state}, {@code stale} and
   * {@code running} is null when it has none.
   */
  public record Template(
      State state,
      String version,
      boolean stale,
      String savedBy,
      Instant savedAt,
      String note,
      boolean running,
      Build build) {

    public Template {
      Objects.requireNonNull(state, "state");
    }

    /** The template of a box that has no container engine to build one. */
    public static Template unavailable() {
      return new Template(State.UNAVAILABLE, null, false, null, null, null, false, null);
    }
  }

  /**
   * The last template verb of this server's that did not succeed: which ({@code verb}, as the wire
   * says it), who asked ({@code by}, a person id) and when, and, for a reader who builds and edits
   * the template alone, why in the server's words and what to do ({@code remedy} as its parts).
   */
  public record Failure(
      String verb, String by, Instant at, String reason, List<Map<String, Object>> remedy) {

    public Failure {
      Objects.requireNonNull(verb, "verb");
      Objects.requireNonNull(by, "by");
      Objects.requireNonNull(at, "at");
      Objects.requireNonNull(reason, "reason");
      remedy = remedy == null ? null : List.copyOf(remedy);
    }
  }

  /** A workspace that kept its size when a new one was applied, and why. */
  public record Unsized(String workspace, String reason) {}

  /**
   * A size on its way to a project's existing workspaces: {@code pending} while it is applied, and
   * the workspaces that kept their old size once it was.
   */
  public record Sizing(boolean pending, List<Unsized> failed) {

    public Sizing {
      failed = List.copyOf(failed);
    }
  }

  /**
   * What the box knows of a project beside its definition, read from memory inside the transaction
   * or snapshot that renders it: never Incus.
   */
  public interface Facts {

    /**
     * {@code project}'s template as last read, judged against {@code definition}; empty when
     * unread.
     */
    Optional<Template> template(String project, ProjectDefinition definition);

    /** Where a size change of {@code project} stands; empty when none is under way or failed. */
    Optional<Sizing> sizing(String project);

    /**
     * A change about to commit moves {@code project}'s size from {@code from} (null when it had
     * none): the size is on its way to the workspaces from now, so the environment it renders says
     * so.
     */
    void resizes(String project, ProjectDefinition.Resources from);

    /** The last template verb of {@code project} that failed; empty when the last one did not. */
    Optional<Failure> failure(String project);

    /**
     * A verb about to commit asks {@code project}'s template of the box: what failed before is no
     * longer the last word, and a build ({@code builder} its builder's handle, null for any other
     * verb) is under way from {@code at}, so the environment it renders says building.
     */
    void asks(String project, String builder, Instant at);
  }

  /**
   * What a {@code PUT} asks: the repositories, each its address and folder (null when not asked),
   * the size (null when not asked), and the tag of the environment its writer read.
   */
  public record Change(List<Repo> repositories, ProjectDefinition.Resources computer, String tag) {

    public Change {
      repositories = repositories == null ? null : List.copyOf(repositories);
      Objects.requireNonNull(tag, "tag");
    }
  }

  /**
   * A change's answer: the environment after it, whether it set the channel up, the cursor it is
   * true at, the project it is, and whether it moved the size (from none included), which is then
   * on its way to the workspaces.
   */
  public record Changed(
      Map<String, Object> environment, boolean setUp, long seq, String project, boolean resized) {}

  /**
   * A template verb's answer: the environment after it as its asker reads it, whether it began
   * something ({@code false}: it was under way already, and nothing was written), the cursor it is
   * true at, and the project it is.
   */
  public record Asked(Map<String, Object> environment, boolean began, long seq, String project) {}

  /** A channel and the project its Environment is. */
  public record Linked(String channelId, String project) {}

  /** A template verb was asked of a box that builds no templates. */
  public static final class NoEngine extends RuntimeException {
    NoEngine() {
      super("This server has no container engine, so it builds no templates.");
    }
  }

  /** The change was asked over an environment that changed since its writer read it. */
  public static final class Stale extends RuntimeException {
    Stale() {
      super("The Environment changed since you read it.");
    }

    Stale(String message) {
      super(message);
    }
  }

  record Seen(String channelId, String channelName, String project, ProjectStore.ProjectRow row) {

    /** The definition, null while none is catalogued or what is catalogued cannot be read. */
    ProjectDefinition definition() {
      if (row == null) {
        return null;
      }
      try {
        return row.definition();
      } catch (IllegalArgumentException unreadable) {
        return null;
      }
    }
  }

  private record Held(String channelName, String project, String shown, String current) {}

  /**
   * A channel's Environment as stored, the fingerprint of what it was last told, and its template's
   * current version as stored ({@link TemplateCurrent}).
   */
  private record Told(Seen seen, String shown, String current) {}

  /** Whose thread's own computer workspace {@code ?2} of project {@code ?1} is. */
  private static final String OWNER_SQL =
      """
      SELECT t.owner_id FROM thread_computers h JOIN threads t ON t.id = h.thread_id
      WHERE h.project = ?1 AND h.workspace = ?2 AND h.shared = 0""";

  private static final String HELD_SQL =
      """
      SELECT c.name, e.project, e.shown, e.template_current
      FROM channels c
      LEFT JOIN channel_environments e ON e.channel_id = c.id
      WHERE c.id = ?1""";

  private static final String LINK_SQL =
      """
      INSERT INTO channel_environments (channel_id, project) VALUES (?1, ?2)
      ON CONFLICT (channel_id) DO UPDATE SET project = excluded.project""";

  private static final String SHOWN_SQL =
      "UPDATE channel_environments SET shown = ?2, shown_seq = ?3 WHERE channel_id = ?1";

  final Sqlite db;
  final StreamLog streamLog;
  final InstantSource clock;
  private final MessagingAccess access;
  private final ProjectStore projects;

  public EnvironmentStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
    this.projects = new ProjectStore(db);
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /**
   * Channel {@code channelId}'s Environment as member {@code personId} reads it, true at the
   * answer's cursor; the channel's not found for anyone else. A project is read as its channel's
   * member reaches it (rule 5): their scope does not hide it.
   */
  public Positioned<Map<String, Object>> read(String personId, String channelId, Facts facts) {
    return db.read(
        () -> {
          var seen = seen(personId, channelId);
          if (seen.row() != null) {
            var decided =
                Access.decide(
                    Actor.current(),
                    Action.READ,
                    Resources.throughChannel(
                        Resources.project(seen.row().name(), seen.row().createdBy())));
            if (!(decided instanceof Decision.Allowed)) {
              throw MessagingNotFoundException.channel();
            }
          }
          return new Positioned<>(
              personal(seen, personId, render(seen, facts), facts), streamLog.position());
        });
  }

  /**
   * The project member {@code personId}'s change of channel {@code channelId}'s Environment would
   * write: the one it is, or the one named like the channel that setting it up makes.
   */
  public String projectFor(String personId, String channelId) {
    return db.read(
        () -> {
          var seen = seen(personId, channelId);
          return seen.row() != null ? seen.project() : seen.channelName();
        });
  }

  /**
   * Member {@code personId}'s {@code change} of channel {@code channelId}'s Environment, in one
   * transaction: refused when it changed since its tag was read, and to anyone who may not
   * configure its project (rule 1); a change that changes nothing writes nothing and tells nothing.
   * On a channel not set up it makes the project named like the channel and links it (rule 3), or
   * links the one of its name, which is refused while another channel's Environment is that
   * project: a project is one channel's.
   */
  public Changed change(String personId, String channelId, Change change, Facts facts) {
    return db.transaction(
        () -> {
          var seen = seen(personId, channelId);
          if (seen.definition() != null) {
            if (!configures(seen.row().name(), seen.row().createdBy())) {
              throw new MessagingRefusedException(NOT_YOURS);
            }
          } else {
            var named = projects.findByName(seen.channelName());
            if (!configures(
                seen.channelName(),
                named.map(ProjectStore.ProjectRow::createdBy).orElse(Actor.current().handle()))) {
              throw new MessagingRefusedException(
                  named.isPresent()
                      ? "A project named "
                          + seen.channelName()
                          + " already exists, and only someone who may configure it links this"
                          + " channel to it."
                      : NOT_YOURS);
            }
          }
          if (!EnvironmentObjects.tagOf(seen.definition()).equals(change.tag())) {
            throw new Stale();
          }
          var changed =
              seen.definition() != null ? changed(seen, change, facts) : setUp(seen, change, facts);
          var after = seenAfter(new Seen(channelId, seen.channelName(), changed.project(), null));
          return new Changed(
              personal(after, personId, changed.environment(), facts),
              changed.setUp(),
              changed.seq(),
              changed.project(),
              changed.resized());
        });
  }

  private Changed changed(Seen seen, Change change, Facts facts) {
    var held = seen.definition();
    var next = EnvironmentChanges.applied(held, change);
    if (next.equals(held)) {
      return new Changed(render(seen, facts), false, streamLog.position(), seen.project(), false);
    }
    var values = new LinkedHashMap<Section, String>();
    if (change.repositories() != null) {
      values.put(Section.REPOS, ProjectDefinitionJson.section(next, Section.REPOS));
    }
    var resized = !Objects.equals(held.resources(), next.resources());
    if (resized) {
      values.put(Section.RESOURCES, ProjectDefinitionJson.section(next, Section.RESOURCES));
    }
    projects.writeSections(seen.project(), values, Map.of());
    if (resized) {
      facts.resizes(seen.project(), held.resources());
    }
    var after = seenAfter(seen);
    var environment = render(after, facts);
    var seq = tellAllInTx(after, environment, facts);
    return new Changed(environment, false, seq, seen.project(), resized);
  }

  private Changed setUp(Seen seen, Change change, Facts facts) {
    var name = seen.channelName();
    try {
      NameValidator.requireNewProjectName(name);
    } catch (IllegalArgumentException refused) {
      throw new IllegalArgumentException(
          "This channel's name cannot name a project: " + refused.getMessage(), refused);
    }
    var beforeAgents = ChannelAgents.offered(db, seen.channelId());
    if (projects.findByName(name).isPresent()) {
      db.execute(LINK_SQL, seen.channelId(), name);
      var linked = seenAfter(new Seen(seen.channelId(), name, name, null));
      var environment = render(linked, facts);
      tell(linked, environment);
      ChannelAgents.announceOfferChanged(
          db,
          StreamLog.Audience.channel(seen.channelId()),
          beforeAgents,
          EnvironmentObjects.offeredBy(linked.definition()),
          clock.instant());
      streamLog.append(
          StreamLog.Audience.company(),
          StreamLog.EventType.FOUNDATIONS_CHANGED,
          Map.of("kind", "template", "id", name),
          clock.instant());
      return new Changed(environment, true, streamLog.position(), name, false);
    }
    var made =
        EnvironmentChanges.applied(
            new ProjectDefinition(
                name,
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                ProjectDefinition.Agent.created(
                    EnvironmentObjects.CHATTING.getFirst(), EnvironmentObjects.CHATTING)),
            change);
    projects.create(made);
    db.execute(LINK_SQL, seen.channelId(), name);
    var after = seenAfter(new Seen(seen.channelId(), name, name, null));
    var environment = render(after, facts);
    tell(after, environment);
    ChannelAgents.announceOfferChanged(
        db,
        StreamLog.Audience.channel(seen.channelId()),
        beforeAgents,
        EnvironmentObjects.offeredBy(after.definition()),
        clock.instant());
    streamLog.append(
        StreamLog.Audience.company(),
        StreamLog.EventType.FOUNDATIONS_CHANGED,
        Map.of("kind", "template", "id", name),
        clock.instant());
    return new Changed(environment, true, streamLog.position(), name, false);
  }

  /**
   * Re-tells channel {@code channelId}'s Environment as it is now, when it is not what the channel
   * was last told: answers whether it told it. One a change or a build moved, or one changed out of
   * band (the command line, a sync) that a pass finds.
   */
  public boolean retell(String channelId, Facts facts) {
    return retell(channelId, facts, false);
  }

  /**
   * As {@link #retell(String, Facts)}; told even when it is what the channel was last told when
   * {@code again}: a reader was answered it without its template, which this tells. A pass that
   * finds nothing moved reads, and begins no write. Its template's current version is stored as it
   * is told ({@link TemplateCurrent#store}); one that is not what is stored though the channel was
   * told this Environment (a database walked from before it was stored) is stored with no event of
   * the Environment, each computer it reaches told.
   */
  public boolean retell(String channelId, Facts facts, boolean again) {
    return retell(channelId, facts, again, true);
  }

  /**
   * Re-tells channel {@code channelId}'s Environment, optionally deferring {@link
   * TemplateCurrent#store} so multi-channel fan-outs emit all {@code environment.changed} events
   * before {@code computer.changed}.
   */
  public boolean retell(String channelId, Facts facts, boolean again, boolean storeCurrent) {
    if (!again
        && db.read(
                () ->
                    held(channelId)
                        .map(
                            held -> {
                              var environment = render(held.seen(), facts);
                              return EnvironmentObjects.fingerprint(environment)
                                      .equals(held.shown())
                                  && (!storeCurrent
                                      || TemplateCurrent.kept(environment, held.current()));
                            }))
            .orElse(true)) {
      return false;
    }
    return db.transaction(
        () -> {
          var held = held(channelId);
          if (held.isEmpty()) {
            return false;
          }
          var environment = render(held.get().seen(), facts);
          if (!again && EnvironmentObjects.fingerprint(environment).equals(held.get().shown())) {
            if (storeCurrent) {
              TemplateCurrent.store(
                  db, streamLog, held.get().seen().project(), environment, clock.instant());
            }
            return false;
          }
          if (storeCurrent) {
            tell(held.get().seen(), environment);
          } else {
            tellOnly(held.get().seen(), environment);
          }
          return true;
        });
  }

  /** Emits {@code environment.changed} for an unlinked channel (e.g. after template detach). */
  public void tellUnlinked(String channelId, Facts facts) {
    db.transaction(
        () -> {
          var row =
              db.queryOne(
                  "SELECT c.name, e.project FROM channels c"
                      + " LEFT JOIN channel_environments e ON e.channel_id = c.id WHERE c.id = ?1",
                  r -> Map.entry(r.text(0), Optional.ofNullable(r.text(1))),
                  channelId);
          if (row.isEmpty() || row.get().getValue().isPresent()) {
            return;
          }
          var unset = new Seen(channelId, row.get().getKey(), null, null);
          streamLog.append(
              StreamLog.Audience.channel(channelId),
              StreamLog.EventType.ENVIRONMENT_CHANGED,
              render(unset, facts),
              clock.instant());
        });
  }

  private Optional<Told> held(String channelId) {
    return db.queryOne(
            HELD_SQL,
            row -> new Held(row.text(0), row.text(1), row.text(2), row.text(3)),
            channelId)
        .filter(held -> held.project() != null)
        .map(
            held ->
                new Told(
                    new Seen(
                        channelId,
                        held.channelName(),
                        held.project(),
                        projects.findByName(held.project()).orElse(null)),
                    held.shown(),
                    held.current()));
  }

  /**
   * What reader {@code personId} is told beside channel {@code seen}'s Environment {@code
   * environment}: whether they may change it or set it up (never over a project of its name that
   * another channel's Environment is), and their own workspaces that kept their old size by name.
   */
  Map<String, Object> personal(
      Seen seen, String personId, Map<String, Object> environment, Facts facts) {
    if (seen.definition() == null) {
      var named = projects.findByName(seen.channelName());
      var setUp =
          NameValidator.isNewProjectName(seen.channelName())
              && configures(
                  seen.channelName(),
                  named.map(ProjectStore.ProjectRow::createdBy).orElse(Actor.current().handle()));
      return EnvironmentObjects.personal(
          environment,
          new EnvironmentObjects.May(false, setUp, false),
          List.of(),
          Optional.empty());
    }
    var mine =
        facts.sizing(seen.project()).map(Sizing::failed).orElse(List.of()).stream()
            .filter(
                unsized ->
                    db.queryOne(OWNER_SQL, row -> row.text(0), seen.project(), unsized.workspace())
                        .filter(personId::equals)
                        .isPresent())
            .toList();
    return EnvironmentObjects.personal(
        environment,
        new EnvironmentObjects.May(
            configures(seen.row().name(), seen.row().createdBy()),
            false,
            EnvironmentTemplate.builds(seen)),
        mine,
        facts.failure(seen.project()));
  }

  /**
   * The channels named like a catalogued project that are not linked to it: the ones the upgrade
   * left for someone who may configure the project to link (V5 rule 4).
   */
  public List<String> unlinkedNamesakes() {
    return db.read(
        () ->
            db.query(
                """
                SELECT c.name FROM channels c
                JOIN projects p ON p.name = c.name
                LEFT JOIN channel_environments e ON e.channel_id = c.id
                WHERE e.channel_id IS NULL AND p.name <> ?1
                ORDER BY c.name""",
                row -> row.text(0),
                DefaultCompanyTemplate.PROJECT));
  }

  /** Every channel whose Environment is a project, and that project. */
  public List<Linked> linked() {
    return db.read(
        () ->
            db.query(
                "SELECT channel_id, project FROM channel_environments ORDER BY channel_id",
                row -> new Linked(row.text(0), row.text(1))));
  }

  /** Project {@code project}'s definition as catalogued now; empty when none can be read. */
  public Optional<ProjectDefinition> definition(String project) {
    return db.read(
        () ->
            projects
                .findByName(project)
                .map(row -> new Seen(null, null, project, row).definition()));
  }

  /**
   * The comma-separated channel names each project is the Environment of, by project, as {@code db}
   * holds them: what {@code sail project list} shows beside each project.
   */
  public static Map<String, String> channelNames(Sqlite db) {
    return db.read(
        () -> {
          var named = new LinkedHashMap<String, String>();
          db.query(
                  "SELECT e.project, c.name FROM channel_environments e"
                      + " JOIN channels c ON c.id = e.channel_id ORDER BY e.project, c.name",
                  row -> Map.entry(row.text(0), row.text(1)))
              .forEach(
                  entry -> named.merge(entry.getKey(), entry.getValue(), (a, b) -> a + ", " + b));
          return Map.copyOf(named);
        });
  }

  /** All channels whose Environment is template {@code project}, ordered by channel id. */
  public List<String> channelsOf(String project) {
    return db.read(
        () ->
            db.query(
                "SELECT channel_id FROM channel_environments WHERE project = ?1"
                    + " ORDER BY channel_id",
                row -> row.text(0),
                project));
  }

  /** First channel whose Environment project {@code project} is, if any. */
  public Optional<String> channelOf(String project) {
    var channels = channelsOf(project);
    return channels.isEmpty() ? Optional.empty() : Optional.of(channels.getFirst());
  }

  /**
   * Links channel {@code channelId}'s Environment to catalogued project {@code project}, as the
   * migration links a channel to the project of its name: for a fixture that makes both after it.
   */
  public void link(String channelId, String project) {
    db.transaction(() -> db.execute(LINK_SQL, channelId, project));
  }

  private static boolean configures(String project, String createdBy) {
    return Access.decide(Actor.current(), Action.CONFIGURE, Resources.project(project, createdBy))
        instanceof Decision.Allowed;
  }

  Seen seen(String personId, String channelId) {
    var channel = access.requireChannelMember(personId, channelId);
    var project =
        db.queryOne(
                "SELECT project FROM channel_environments WHERE channel_id = ?1",
                row -> row.text(0),
                channelId)
            .orElse(null);
    return new Seen(
        channelId,
        channel.channelName(),
        project,
        project == null ? null : projects.findByName(project).orElse(null));
  }

  private Seen seenAfter(Seen seen) {
    return new Seen(
        seen.channelId(),
        seen.channelName(),
        seen.project(),
        projects.findByName(seen.project()).orElseThrow());
  }

  /**
   * Emits {@code environment.changed} to {@code primary} (if non-null) and every sibling channel
   * bound to {@code project}, THEN updates {@link TemplateCurrent} once so every {@code
   * environment.changed} precedes {@code computer.changed}; returns the final stream cursor.
   */
  long tellAllInTx(Seen primary, Map<String, Object> primaryEnv, Facts facts) {
    var project = primary.project();
    var at = clock.instant();
    if (primary.channelId() != null) {
      tellOnly(primary, primaryEnv);
    }
    var channels =
        db.query(
            "SELECT channel_id FROM channel_environments WHERE project = ?1 ORDER BY channel_id",
            row -> row.text(0),
            project);
    for (var siblingId : channels) {
      if (!siblingId.equals(primary.channelId())) {
        held(siblingId).ifPresent(other -> tellOnly(other.seen(), render(other.seen(), facts)));
      }
    }
    if (primary.channelId() == null && channels.isEmpty()) {
      StreamLog.foundationChanged(db, StreamLog.Audience.company(), "template", project, at);
    }
    TemplateCurrent.store(db, streamLog, project, primaryEnv, at);
    return streamLog.position();
  }

  private long tellOnly(Seen seen, Map<String, Object> environment) {
    var seq =
        streamLog.append(
            StreamLog.Audience.channel(seen.channelId()),
            StreamLog.EventType.ENVIRONMENT_CHANGED,
            environment,
            clock.instant());
    db.execute(SHOWN_SQL, seen.channelId(), EnvironmentObjects.fingerprint(environment), seq);
    return seq;
  }

  long tell(Seen seen, Map<String, Object> environment) {
    var seq = tellOnly(seen, environment);
    TemplateCurrent.store(db, streamLog, seen.project(), environment, clock.instant());
    return seq;
  }

  Map<String, Object> render(Seen seen, Facts facts) {
    var fallback =
        seen.definition() != null
            ? Optional.<DefaultCompanyTemplate.Fallback>empty()
            : DefaultCompanyTemplate.fallback(db, projects);
    return EnvironmentObjects.environment(
        seen.channelId(),
        seen.project(),
        seen.row(),
        seen.definition(),
        facts,
        seen.definition() == null ? Optional.empty() : TemplateEdits.find(db, seen.project()),
        fallback,
        this::ids);
  }

  /** The person id of each of {@code handles} the roster holds, in one statement; none for none. */
  private Map<String, String> ids(Set<String> handles) {
    if (handles.isEmpty()) {
      return Map.of();
    }
    var marks = String.join(", ", handles.stream().map(handle -> "?").toList());
    var found = new LinkedHashMap<String, String>();
    db.query(
            "SELECT handle, id FROM fdes WHERE handle IN (" + marks + ")",
            row -> Map.entry(row.text(0), row.text(1)),
            handles.toArray())
        .forEach(entry -> found.put(entry.getKey(), entry.getValue()));
    return found;
  }
}
