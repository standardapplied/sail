/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.Map;
import java.util.Objects;

/**
 * The current version of a channel's template as the box last read it, stored beside the channel's
 * Environment ({@code channel_environments.template_current}) so that a thread's computer says it
 * in the one query that reads the thread, beside the version the computer was cloned from (V5 rule
 * 16: "v4 · v5 is current"), and a thread needs no Environment to say it. It is the version of the
 * Environment the channel was last told ({@link EnvironmentStore#retell}), stored with that
 * telling: a box whose Incus does not answer, and a template not read yet, say nothing of it, so
 * what is stored is kept; a template that has no current version stores none. Each time it moves,
 * every computer of its own a thread of the channel has is told again ({@link
 * ComputerStore#templateMoved}), since it is part of what that computer says.
 */
final class TemplateCurrent {

  /** Migration 1020's column: null until the box's first read of the template is told. */
  static final String MIGRATION =
      "ALTER TABLE channel_environments ADD COLUMN template_current TEXT";

  /**
   * Joins, to thread {@code t} and its computer {@code h}, the Environment {@code e} (or the
   * default company template {@code dt} when the channel has no own Environment) whose {@code
   * template_current} that computer is told beside: its channel's, while the computer is the
   * thread's own (never the workspace it shares with its owner's other threads, which was cloned
   * from no version of it) and a workspace of the project the Environment still is.
   */
  static final String OF_A_COMPUTER =
      """
      LEFT JOIN channel_environments e
        ON e.channel_id = t.channel_id
      LEFT JOIN default_template dt
        ON dt.id = 1 AND e.channel_id IS NULL AND dt.project = h.project AND h.shared = 0
      LEFT JOIN templates tp
        ON tp.slug = h.project AND h.shared = 0""";

  /**
   * The SQL expression selecting the computer's current template version across {@link
   * #OF_A_COMPUTER}.
   */
  static final String COLUMN =
      "CASE WHEN h.shared = 0 THEN COALESCE("
          + "tp.template_current, "
          + "CASE WHEN e.project = h.project THEN e.template_current END, "
          + "CASE WHEN e.channel_id IS NULL THEN dt.template_current END) END";

  /**
   * Compact JSON summary of the runner assigned to {@code h.runner_id}, or {@code NULL} for a local
   * box computer. Uses a primary-key subquery so no JOIN alias collides across callers.
   */
  static final String RUNNER_REF_SQL =
      "CASE WHEN h.runner_id IS NOT NULL THEN COALESCE("
          + "(SELECT json_object('id', rn.id, 'name', rn.name, 'kind', rn.kind)"
          + " FROM runners rn WHERE rn.id = h.runner_id),"
          + " json_object('id', h.runner_id)) END";

  private static final String MOVED_TEMPLATE_SQL =
      """
      UPDATE templates SET template_current = ?2
      WHERE slug = ?1 AND template_current IS NOT ?2""";

  private static final String MOVED_PROJECT_CHANNELS_SQL =
      """
      UPDATE channel_environments SET template_current = ?2
      WHERE project = ?1 AND template_current IS NOT ?2""";

  private static final String MOVED_DEFAULT_SQL =
      """
      UPDATE default_template SET template_current = ?2
      WHERE id = 1 AND project = ?1 AND template_current IS NOT ?2""";

  private TemplateCurrent() {}

  /** Applies the JSON summary produced by {@link #RUNNER_REF_SQL} onto {@code base}. */
  static ThreadStore.Computer withRunnerJson(ThreadStore.Computer base, String runnerJson) {
    if (base == null || runnerJson == null || runnerJson.isBlank()) {
      return base;
    }
    var parsed = ai.singlr.sail.config.YamlUtil.parseJsonLine(runnerJson, 4096);
    var id = parsed.get("id") instanceof String value && !value.isBlank() ? value : null;
    if (id == null) {
      return base;
    }
    var name = parsed.get("name") instanceof String value && !value.isBlank() ? value : null;
    var kind = parsed.get("kind") instanceof String value && !value.isBlank() ? value : null;
    return new ThreadStore.Computer(
        base.project(),
        base.workspace(),
        base.state(),
        base.templateVersion(),
        base.since(),
        base.shared(),
        base.templateCurrent(),
        id,
        name,
        kind,
        base.changedFiles(),
        base.keepAlive());
  }

  /**
   * Whether {@code environment}, a channel's as rendered, says what its template's current version
   * is: its template was read and Incus answered.
   */
  static boolean known(Map<String, Object> environment) {
    return environment.get("template") instanceof Map<?, ?> template
        && !EnvironmentStore.State.UNAVAILABLE.wire().equals(template.get("state"));
  }

  /** The current version of its template {@code environment} says, null when it says none. */
  static String of(Map<String, Object> environment) {
    return environment.get("template") instanceof Map<?, ?> template
            && template.get("version") instanceof String version
        ? version
        : null;
  }

  /** Whether {@code held}, the version stored, is still what {@code environment} leaves stored. */
  static boolean kept(Map<String, Object> environment, String held) {
    return !known(environment) || Objects.equals(of(environment), held);
  }

  /**
   * Stores what {@code environment}, channel {@code channelId}'s as it is told, says of its
   * template, in the caller's transaction, and tells each computer of the channel's threads at
   * {@code at} when that moved it: a version no longer the one stored, or none where one was.
   */
  static void store(
      Sqlite db, StreamLog streamLog, String project, Map<String, Object> environment, Instant at) {
    if (!known(environment) || project == null) {
      return;
    }
    storeForProject(db, streamLog, project, of(environment), at);
  }

  /**
   * Stores current version {@code version} for named template {@code project} across {@code
   * templates}, bound {@code channel_environments}, and {@code default_template} (if default),
   * emitting {@code computer.changed} once for all non-gone sandboxes of {@code project}.
   */
  static boolean storeForProject(
      Sqlite db, StreamLog streamLog, String project, String version, Instant at) {
    db.execute(MOVED_TEMPLATE_SQL, project, version);
    var moved = db.changes() > 0;
    db.execute(MOVED_PROJECT_CHANNELS_SQL, project, version);
    moved = moved || db.changes() > 0;
    db.execute(MOVED_DEFAULT_SQL, project, version);
    moved = moved || db.changes() > 0;
    if (moved) {
      ComputerStore.templateMovedForProject(db, streamLog, project, at);
    }
    return moved;
  }
}
