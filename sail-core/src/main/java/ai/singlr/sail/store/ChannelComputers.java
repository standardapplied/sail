/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.Objects;

/**
 * Whose a thread's own computer is, as the store says it: the workspace a thread's computer of its
 * own is ({@code thread_computers}, never a shared one), in the project its channel's Environment
 * is ({@code channel_environments}), of a thread the person owns, in a channel they are still a
 * member who still acts in the thread ({@link MessagingAccess#OWNER_ACTS}: active on the roster,
 * and seeing the thread). The fact a workspace's door selects before it asks {@code Access} with
 * {@code Resources.throughChannel} (V5 rule 5: membership is the grant), never read from a request
 * or from an instance's label alone.
 */
public final class ChannelComputers {

  private static final String OWNS_SQL =
      """
      SELECT 1
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      JOIN channel_environments e ON e.channel_id = t.channel_id AND e.project = h.project
      JOIN fdes owner ON owner.id = t.owner_id
      WHERE h.project = ?1 AND h.workspace = ?2 AND owner.handle = ?3
        AND h.shared = 0 AND h.state <> 'gone'
        AND (?4 IS NULL OR h.thread_id = ?4)"""
          + " AND "
          + MessagingAccess.OWNER_ACTS;

  private final Sqlite db;

  public ChannelComputers(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /**
   * Whether workspace {@code workspace} of {@code project} is the own computer of a thread the
   * person {@code handle} owns, in the channel whose Environment {@code project} is and of which
   * they are a member who has not left; when {@code threadId} is not null (the thread its instance
   * is labelled for), of that thread alone.
   */
  public boolean owns(String handle, String project, String workspace, String threadId) {
    if (handle == null) {
      return false;
    }
    return db.read(
        () ->
            db.queryOne(OWNS_SQL, row -> row.integer(0), project, workspace, handle, threadId)
                .isPresent());
  }
}
