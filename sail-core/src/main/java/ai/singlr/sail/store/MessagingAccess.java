/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.Objects;

/**
 * The single messaging visibility rule: a person accesses a channel only as an active member
 * ({@code left_at IS NULL}), and a thread only as an active member of its channel and, when
 * restricted, a participant. No admin bypass exists; every refusal answers as absent.
 */
public final class MessagingAccess {

  record ChannelAccess(String channelId, String channelName, long readThrough) {}

  record ThreadAccess(String channelId, long lastSeq) {}

  /**
   * Whether the person the SQL expression {@code person} names may see thread {@code t}: every
   * query that reads threads for a person carries this one predicate.
   */
  static String visible(String person) {
    return """
        (t.visibility = 'channel'
         OR EXISTS (
             SELECT 1
             FROM thread_participants p
             WHERE p.thread_id = t.id AND p.member_id = %s))"""
        .formatted(person);
  }

  /** How far {@code person} has read thread {@code t}: 0 when they read nothing. */
  static String lastRead(String person) {
    return """
        COALESCE(
            (SELECT r.seq
             FROM thread_reads r
             WHERE r.thread_id = t.id AND r.person_id = %s), 0)"""
        .formatted(person);
  }

  /** Whether thread {@code t} holds a message {@code person} may see and has not read. */
  static String unread(String person) {
    return visible(person) + " AND t.last_seq > " + lastRead(person);
  }

  static final String VISIBLE = visible("?2");

  /** A thread's row as the person {@code ?2} names sees it ({@code ThreadStore#mapThread}). */
  static final String THREAD_COLUMNS =
      """
      t.id, t.client_id, t.channel_id, t.title, t.visibility, t.owner_id,
      t.last_seq, t.last_author_id, t.last_text, t.last_at, t.activity, t.created_at,
      (SELECT group_concat(p.member_id)
       FROM thread_participants p
       WHERE p.thread_id = t.id) AS participants,
      """
          + lastRead("?2")
          + " AS last_read_seq";

  private static final String MEMBER_OF_THREADS_CHANNEL =
      """
      FROM threads t
      JOIN channel_members m
        ON m.channel_id = t.channel_id AND m.member_id = ?2 AND m.left_at IS NULL
      WHERE t.id = ?1 AND
      """
          + VISIBLE;

  static final String CHANNEL_ACCESS_SQL =
      """
      SELECT c.id, c.name, m.read_through
      FROM channel_members m
      JOIN channels c ON c.id = m.channel_id
      WHERE m.channel_id = ?1 AND m.member_id = ?2 AND m.left_at IS NULL""";

  static final String THREAD_ACCESS_SQL =
      "SELECT t.channel_id, t.last_seq " + MEMBER_OF_THREADS_CHANNEL;

  static final String THREAD_DETAIL_SQL =
      "SELECT " + THREAD_COLUMNS + " " + MEMBER_OF_THREADS_CHANNEL;

  private final Sqlite db;

  public MessagingAccess(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  ChannelAccess requireChannelMember(String personId, String channelId) {
    requireInScope();
    return db.queryOne(
            CHANNEL_ACCESS_SQL,
            row -> new ChannelAccess(row.text(0), row.text(1), row.integer(2)),
            channelId,
            personId)
        .orElseThrow(MessagingNotFoundException::channel);
  }

  ThreadAccess requireThreadAccess(String personId, String threadId) {
    requireInScope();
    return db.queryOne(
            THREAD_ACCESS_SQL,
            row -> new ThreadAccess(row.text(0), row.integer(1)),
            threadId,
            personId)
        .orElseThrow(MessagingNotFoundException::thread);
  }

  ThreadStore.Thread requireThread(String personId, String threadId) {
    requireInScope();
    return db.queryOne(THREAD_DETAIL_SQL, ThreadStore::mapThread, threadId, personId)
        .orElseThrow(MessagingNotFoundException::thread);
  }

  private void requireInScope() {
    if (!db.inScope()) {
      throw new IllegalStateException(
          "Messaging access must be checked inside the read snapshot or write transaction it"
              + " guards.");
    }
  }
}
