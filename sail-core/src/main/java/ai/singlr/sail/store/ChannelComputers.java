/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Secrets;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Whose a thread's own computer is, as the store says it: the workspace a thread's computer of its
 * own is ({@code thread_computers}, never a shared one), in the project its channel's Environment
 * is ({@code channel_environments}), of a thread the person owns, in a channel they are still a
 * member who still acts in the thread ({@link MessagingAccess#OWNER_ACTS}: active on the roster,
 * and seeing the thread), or the person's own reusable standalone sign-in workspace ({@code
 * signin-<8hex>}) in a project offered by a channel they actively belong to. The fact a workspace's
 * door selects before it asks {@code Access} with {@code Resources.throughChannel} (V5 rule 5:
 * membership is the grant), never read from a request or from an instance's label alone; and the
 * state of such a computer, which is what a door that starts a workspace by its name asks before it
 * starts one (V5 rule 13).
 */
public final class ChannelComputers {

  /** Prefix of {@code user.sail.thread} labels on reusable per-person sign-in containers. */
  public static final String SIGN_IN_TAG_PREFIX = "signin:";

  /** Prefix of workspace names for reusable per-person standalone sign-in containers. */
  public static final String SIGN_IN_WORKSPACE_PREFIX = "signin-";

  private static final String OWNS_SQL =
      """
      SELECT 1
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      LEFT JOIN channel_environments e ON e.channel_id = t.channel_id
      LEFT JOIN default_template dt ON dt.id = 1
      JOIN fdes owner ON owner.id = t.owner_id
      WHERE h.project = ?1 AND h.workspace = ?2 AND owner.handle = ?3
        AND (t.template = h.project OR e.project = h.project OR dt.project = h.project)
        AND h.shared = 0 AND h.state <> 'gone'
        AND (?4 IS NULL OR h.thread_id = ?4)"""
          + " AND "
          + MessagingAccess.OWNER_ACTS;

  private static final String SIGN_IN_PROJECT_SQL =
      """
      SELECT 1
      FROM channel_members m
      LEFT JOIN channel_environments e ON e.channel_id = m.channel_id
      LEFT JOIN default_template dt ON dt.id = 1 AND e.channel_id IS NULL
      WHERE m.member_id = ?1 AND m.left_at IS NULL
        AND COALESCE(e.project, dt.project) = ?2
      LIMIT 1""";

  private static final String ACTIVE_PERSON_BY_HANDLE_SQL =
      "SELECT id FROM fdes WHERE handle = ?1 AND status = 'active'";

  private static final String STATE_SQL =
      """
      SELECT state FROM thread_computers
      WHERE project = ?1 AND workspace = ?2 AND thread_id = ?3 AND shared = 0""";

  private static final String THREADS_FOR_SQL =
      """
      SELECT h.thread_id, t.owner_id
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      JOIN fdes owner ON owner.id = t.owner_id
      WHERE h.project = ?1 AND h.workspace = ?2 AND owner.handle = ?3
        AND h.state <> 'gone'
      ORDER BY h.thread_id ASC""";

  /** One thread backed by a workspace and its owner's person id. */
  public record ThreadOwner(String threadId, String ownerId) {}

  private final Sqlite db;

  public ChannelComputers(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /** Deterministic reusable standalone sign-in workspace name for {@code personId}. */
  public static String signInWorkspaceName(String personId) {
    return SIGN_IN_WORKSPACE_PREFIX + Secrets.hash(personId).substring(0, 8);
  }

  /**
   * Whether workspace {@code workspace} of {@code project} is the own computer of a thread the
   * person {@code handle} owns (or their own standalone {@code signin-<8hex>} workspace), in a
   * channel whose Environment {@code project} is and of which they are an active member; when
   * {@code threadId} is not null (the thread or sign-in tag its instance is labelled for), matching
   * that tag alone.
   */
  public boolean owns(String handle, String project, String workspace, String threadId) {
    if (handle == null) {
      return false;
    }
    return db.read(
        () -> {
          if (db.queryOne(OWNS_SQL, row -> row.integer(0), project, workspace, handle, threadId)
              .isPresent()) {
            return true;
          }
          return workspace != null
              && workspace.startsWith(SIGN_IN_WORKSPACE_PREFIX)
              && ownsSignInInTx(handle, project, workspace, threadId);
        });
  }

  private boolean ownsSignInInTx(String handle, String project, String workspace, String threadId) {
    var personId =
        db.queryOne(ACTIVE_PERSON_BY_HANDLE_SQL, row -> row.text(0), handle).orElse(null);
    if (personId == null || !workspace.equals(signInWorkspaceName(personId))) {
      return false;
    }
    if (threadId != null && !threadId.equals(SIGN_IN_TAG_PREFIX + personId)) {
      return false;
    }
    return db.queryOne(SIGN_IN_PROJECT_SQL, row -> row.integer(0), personId, project).isPresent();
  }

  /**
   * The state the store holds of thread {@code threadId}'s own computer when it is workspace {@code
   * workspace} of {@code project}; empty when it is not. Starting or running ({@link
   * ComputerStore.State#up}) is a start its thread began ({@link ComputerStore#begin}), which its
   * owner's cap of running computers decided, or one under way.
   */
  public Optional<ComputerStore.State> state(String project, String workspace, String threadId) {
    return db.read(
        () ->
            db.queryOne(
                STATE_SQL,
                row -> ComputerStore.State.of(row.text(0)).orElseThrow(),
                project,
                workspace,
                threadId));
  }

  /**
   * Every live (non-{@code gone}) thread backed by workspace {@code workspace} of {@code project}
   * whose owner's handle is {@code handle}.
   */
  public List<ThreadOwner> threadsFor(String handle, String project, String workspace) {
    if (handle == null || handle.isBlank() || project == null || project.isBlank()) {
      return List.of();
    }
    var effectiveWorkspace = workspace == null || workspace.isBlank() ? "main" : workspace;
    return db.read(
        () ->
            db.query(
                THREADS_FOR_SQL,
                row -> new ThreadOwner(row.text(0), row.text(1)),
                project,
                effectiveWorkspace,
                handle));
  }
}
