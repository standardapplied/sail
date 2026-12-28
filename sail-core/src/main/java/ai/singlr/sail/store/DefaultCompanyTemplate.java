/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.RuntimeCatalog;
import ai.singlr.sail.engine.NameValidator;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * The pre-warmed default company template ({@value #PROJECT}): empty repos, standard packages and
 * runtimes, and all chatting harnesses ({@link EnvironmentObjects#CHATTING}), used as a fallback
 * environment for channels that have not set up their own project yet.
 */
public final class DefaultCompanyTemplate {

  /** Reserved catalog project name for the default company template. */
  public static final String PROJECT = NameValidator.DEFAULT_TEMPLATE_PROJECT;

  /** Standard container resources for the default company template. */
  public static final ProjectDefinition.Resources RESOURCES =
      new ProjectDefinition.Resources(2, "8GB", "50GB");

  /** Standard packages installed in the default company template. */
  public static final List<String> PACKAGES =
      List.of("git", "curl", "jq", "python3", "python3-pip", "build-essential", "ripgrep");

  /** Recorded state of the single {@code default_template} row. */
  public record State(String project, String templateCurrent) {}

  /** Fallback default company template metadata rendered when a channel has no Environment yet. */
  record Fallback(String project, ProjectDefinition definition, String templateCurrent) {}

  private static final String FIND_SQL =
      "SELECT project, template_current FROM default_template WHERE id = 1";

  private static final String REGISTER_SQL =
      """
      INSERT INTO default_template (id, project, template_current) VALUES (1, ?1, ?2)
      ON CONFLICT (id) DO UPDATE SET project = excluded.project,
          template_current = COALESCE(excluded.template_current, default_template.template_current)""";

  private static final String UPDATE_CURRENT_SQL =
      "UPDATE default_template SET template_current = ?1"
          + " WHERE id = 1 AND template_current IS NOT ?1";

  private static final String UPDATE_CURRENT_FOR_PROJECT_SQL =
      "UPDATE default_template SET template_current = ?1"
          + " WHERE id = 1 AND project = ?2 AND template_current IS NOT ?1";

  private static final String DEFAULT_COMPUTERS_SQL =
      """
      SELECT h.thread_id, h.project, h.workspace, h.state, h.template_version, h.since, h.shared,
             dt.template_current, t.channel_id, t.visibility, %s, %s, h.changed_files, h.keep_alive
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      LEFT JOIN channel_environments e ON e.channel_id = t.channel_id
      JOIN default_template dt ON dt.id = 1 AND dt.project = h.project
      WHERE e.channel_id IS NULL AND h.shared = 0 AND h.state <> 'gone'
      ORDER BY h.thread_id"""
          .formatted(MessagingAccess.RESTRICTED_PARTICIPANTS_SQL, TemplateCurrent.RUNNER_REF_SQL);

  static final String WAITING_THREADS_SQL =
      """
      SELECT t.id
      FROM threads t
      WHERE t.agent IS NOT NULL
        AND NOT EXISTS (
              SELECT 1 FROM channel_environments e
              WHERE e.channel_id = t.channel_id)
        AND NOT EXISTS (
              SELECT 1 FROM thread_turns u
              WHERE u.thread_id = t.id AND u.ended_at IS NULL)
        AND EXISTS (
              SELECT 1 FROM thread_agents ta
              WHERE ta.thread_id = t.id
                AND t.last_seq > ta.handed
                AND EXISTS (
                    SELECT 1 FROM messages m
                    WHERE m.thread_id = t.id
                      AND m.seq > ta.handed
                      AND m.kind = 'text'
                      AND m.turn IS NULL
                      AND %s))"""
          .formatted(MessagingAccess.MAY_BE_HANDED);

  private DefaultCompanyTemplate() {}

  /** Builds the canonical {@link ProjectDefinition} for {@value #PROJECT}. */
  public static ProjectDefinition definition() {
    var runtimes =
        new ProjectDefinition.Runtimes(Map.of("node", RuntimeCatalog.recipe("node", "22")));
    var agent =
        ProjectDefinition.Agent.created(
            EnvironmentObjects.CHATTING.getFirst(), EnvironmentObjects.CHATTING);
    return new ProjectDefinition(
        PROJECT,
        "Default company environment template",
        RESOURCES,
        null,
        PACKAGES,
        runtimes,
        List.of(),
        null,
        null,
        agent);
  }

  /** Reads the {@code default_template} row if registered. */
  public static Optional<State> find(Sqlite db) {
    return db.read(() -> findInScope(db));
  }

  static Optional<State> findInScope(Sqlite db) {
    return db.queryOne(FIND_SQL, row -> new State(row.text(0), row.text(1)));
  }

  static Optional<Fallback> fallback(Sqlite db, ProjectStore projects) {
    return findInScope(db)
        .map(
            state ->
                new Fallback(
                    state.project(),
                    projects
                        .findByName(state.project())
                        .map(
                            row -> {
                              try {
                                return row.definition();
                              } catch (IllegalArgumentException unreadable) {
                                return null;
                              }
                            })
                        .orElse(null),
                    state.templateCurrent()));
  }

  static void applyFallback(
      Map<String, Object> environmentMap,
      Optional<Fallback> fallback,
      EnvironmentStore.Facts facts) {
    if (fallback.isEmpty() || fallback.get().definition() == null) {
      environmentMap.put("agents_found", List.of());
      return;
    }
    var fb = fallback.get();
    environmentMap.put("agents_found", EnvironmentObjects.offeredBy(fb.definition()));
    var status = new LinkedHashMap<String, Object>();
    status.put("project", fb.project());
    var live = facts.template(fb.project(), fb.definition());
    if (live.isPresent()) {
      status.put("state", live.get().state().wire());
      if (live.get().version() != null) {
        status.put("version", live.get().version());
      }
    } else if (fb.templateCurrent() != null) {
      status.put("state", EnvironmentStore.State.READY.wire());
      status.put("version", fb.templateCurrent());
    } else {
      status.put("state", EnvironmentStore.State.BUILDING.wire());
    }
    environmentMap.put("default_template", status);
  }

  /** Registers or updates the {@code default_template} row for {@code project}. */
  public static void register(Sqlite db, String project, String templateCurrent) {
    db.transaction(
        () -> {
          var previousProject = findInScope(db).map(State::project).orElse(null);
          registerInTx(db, previousProject, project, templateCurrent);
        });
  }

  /**
   * Registers or updates {@code default_template} for {@code project} only when no other custom
   * default template is already configured.
   */
  public static boolean registerIfProject(Sqlite db, String project, String templateCurrent) {
    return db.transaction(
        () -> {
          var previousProject = findInScope(db).map(State::project).orElse(null);
          if (previousProject != null && !previousProject.equals(project)) {
            return false;
          }
          registerInTx(db, previousProject, project, templateCurrent);
          return true;
        });
  }

  private static void registerInTx(
      Sqlite db, String previousProject, String project, String templateCurrent) {
    var beforeAgents =
        previousProject == null
            ? List.<String>of()
            : ChannelAgents.offeredForProject(db, previousProject);
    db.execute(REGISTER_SQL, project, templateCurrent);
    var afterAgents = ChannelAgents.offeredForProject(db, project);
    if (hasUnlinkedChannel(db)) {
      ChannelAgents.announceOfferChanged(
          db, StreamLog.Audience.company(), beforeAgents, afterAgents, DateTimeUtils.now());
    }
  }

  /** Whether at least one channel currently falls back to the default company template. */
  static boolean hasUnlinkedChannel(Sqlite db) {
    return db.queryOne(
            "SELECT 1 FROM channels c WHERE c.archived_at IS NULL AND NOT EXISTS"
                + " (SELECT 1 FROM channel_environments e WHERE e.channel_id = c.id)"
                + " LIMIT 1",
            row -> row.integer(0))
        .isPresent();
  }

  /**
   * Updates {@code default_template.template_current} when it moved, and emits {@code
   * computer.changed} for each non-gone thread computer backed by the default template.
   */
  public static boolean updateCurrent(
      Sqlite db, StreamLog streamLog, String templateCurrent, Instant at) {
    return updateCurrent(db, streamLog, null, templateCurrent, at);
  }

  /**
   * Updates {@code default_template.template_current} only when {@code project} is still the
   * configured default and the version moved, emitting {@code computer.changed} for default-backed
   * thread computers.
   */
  public static boolean updateCurrentForProject(
      Sqlite db, StreamLog streamLog, String project, String templateCurrent, Instant at) {
    return updateCurrent(db, streamLog, project, templateCurrent, at);
  }

  private static boolean updateCurrent(
      Sqlite db, StreamLog streamLog, String requiredProject, String templateCurrent, Instant at) {
    return db.transaction(
        () -> {
          if (requiredProject == null) {
            db.execute(UPDATE_CURRENT_SQL, templateCurrent);
          } else {
            db.execute(UPDATE_CURRENT_FOR_PROJECT_SQL, templateCurrent, requiredProject);
          }
          if (db.changes() == 0) {
            return false;
          }
          record Moved(StreamLog.Audience audience, ThreadStore.Computer computer) {}
          db.query(
                  DEFAULT_COMPUTERS_SQL,
                  row -> {
                    var base =
                        TemplateCurrent.withRunnerJson(
                            ThreadStore.Computer.map(row, 1), row.text(11));
                    var withFiles =
                        base == null || row.isNull(12)
                            ? base
                            : base.withChangedFiles((int) row.integer(12));
                    var computer =
                        withFiles == null ? null : withFiles.withKeepAlive(row.integer(13) != 0);
                    return new Moved(
                        StreamLog.Audience.thread(
                            row.text(8),
                            row.text(0),
                            ThreadStore.Visibility.RESTRICTED.wire().equals(row.text(9))
                                ? MessagingAccess.parseParticipants(row.text(10))
                                : null),
                        computer);
                  })
              .forEach(
                  moved ->
                      streamLog.append(
                          moved.audience(),
                          StreamLog.EventType.COMPUTER_CHANGED,
                          MessagingObjects.computerObject(moved.computer()),
                          at));
          return true;
        });
  }

  /**
   * Syncs {@code default_template.template_current} using {@code store}'s database, stream log, and
   * clock; when the version moved, returns the waiting threads backed by the default template.
   */
  public static List<String> syncCurrent(EnvironmentStore store, String templateCurrent) {
    if (!updateCurrent(store.db, store.streamLog, templateCurrent, store.clock.instant())) {
      return List.of();
    }
    return waitingThreads(store.db);
  }

  /** Returns the currently configured company default template slug, if any. */
  public static Optional<String> currentProject(EnvironmentStore store) {
    return find(store.db).map(State::project);
  }

  /**
   * Threads in channels without their own Environment that have a participating agent, no open
   * turn, and at least one unhandled human text message, to wake once the default template is
   * ready.
   */
  public static List<String> waitingThreads(EnvironmentStore store) {
    return waitingThreads(store.db);
  }

  public static List<String> waitingThreads(Sqlite db) {
    return db.read(() -> db.query(WAITING_THREADS_SQL, row -> row.text(0)));
  }
}
