/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;

/**
 * What of the turns and thread conversations a box holds is left to settle, each read in one
 * snapshot: those nothing owns any more, those whose chat is gone, those never said to their
 * conversation, and the threads whose messages wait for a turn. {@link TurnStore} makes and ends
 * the turns these find.
 */
public final class UnsettledTurns {

  public record Unowned(String session, String threadId) {}

  public record Orphan(String threadId, long turn, boolean neverOpened) {}

  static final String UNOWNED_TURNS_SQL =
      "SELECT u.session, u.thread_id FROM thread_turns u"
          + " JOIN threads t ON t.id = u.thread_id"
          + " WHERE u.ended_at IS NULL"
          + " AND (NOT EXISTS ("
          + "     SELECT 1 FROM thread_agents ta"
          + "     WHERE ta.thread_id = t.id AND ta.agent = u.agent)"
          + " OR NOT "
          + MessagingAccess.OWNER_ACTS
          + ")";

  static final String UNOWNED_CHATS_SQL =
      "SELECT s.id, s.thread_id FROM chat_sessions s"
          + " LEFT JOIN threads t ON t.id = s.thread_id"
          + " WHERE s.thread_id IS NOT NULL AND s.ended_at IS NULL"
          + " AND (t.id IS NULL OR NOT EXISTS ("
          + "     SELECT 1 FROM thread_agents ta"
          + "     WHERE ta.thread_id = t.id AND ta.agent = COALESCE(s.owner_agent, s.harness))"
          + " OR NOT "
          + MessagingAccess.OWNER_ACTS
          + ")";

  static final String ORPHANS_SQL =
      """
      SELECT u.thread_id, u.turn, u.first_item IS NULL
      FROM thread_turns u
      WHERE u.ended_at IS NULL
        AND NOT EXISTS (SELECT 1 FROM chat_sessions s WHERE s.id = u.session)""";

  static final String UNSENT_SQL =
      """
      SELECT u.thread_id, u.turn, u.agent, u.session, u.handed_from, u.handed_to, u.since, u.wake_id
      FROM thread_turns u
      WHERE u.ended_at IS NULL
        AND u.first_item IS NULL
        AND EXISTS (SELECT 1 FROM chat_sessions s WHERE s.id = u.session)""";

  static final String WAITING_THREADS_SQL =
      """
      SELECT t.id
      FROM threads t
      WHERE t.agent IS NOT NULL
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
                      AND m.turn IS NULL))""";

  private final Sqlite db;

  public UnsettledTurns(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /**
   * Every open turn and every open thread conversation whose thread no longer has that agent or
   * whose owner no longer acts under {@link MessagingAccess#OWNER_ACTS}, deduplicated in one read.
   */
  public List<Unowned> unowned() {
    return db.read(
        () -> {
          var found = new LinkedHashSet<Unowned>();
          found.addAll(db.query(UNOWNED_TURNS_SQL, row -> new Unowned(row.text(0), row.text(1))));
          found.addAll(db.query(UNOWNED_CHATS_SQL, row -> new Unowned(row.text(0), row.text(1))));
          return List.copyOf(found);
        });
  }

  /**
   * Open turn rows whose {@code chat_sessions} row was erased, each with whether it ever opened.
   */
  public List<Orphan> orphans() {
    return db.read(
        () ->
            db.query(
                ORPHANS_SQL, row -> new Orphan(row.text(0), row.integer(1), row.integer(2) != 0)));
  }

  /**
   * Open turn rows that never saw {@link TurnStore#opened} whose chat row still exists (asked at
   * start), each without what it was handed: it is undone, never said again.
   */
  public List<TurnStore.Claimed> unsent() {
    return db.read(
        () ->
            db.query(
                UNSENT_SQL,
                row ->
                    new TurnStore.Claimed(
                        row.text(0),
                        row.integer(1),
                        row.text(2),
                        row.text(3),
                        row.integer(4),
                        row.integer(5),
                        row.instant(6),
                        List.of(),
                        row.text(7))));
  }

  /** Threads with an agent, no open turn, and at least one unhanded human text message. */
  public List<String> waitingThreads() {
    return db.read(() -> db.query(WAITING_THREADS_SQL, row -> row.text(0)));
  }

  /** Every chat session id belonging to a thread, loaded once at start to filter tap events. */
  public List<String> threadSessions() {
    return db.read(
        () ->
            db.query(
                "SELECT id FROM chat_sessions WHERE thread_id IS NOT NULL ORDER BY id",
                row -> row.text(0)));
  }
}
