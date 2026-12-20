/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.util.List;
import java.util.Objects;

/**
 * Routine desk-thread creation, change announcements (K3h), and SQLite thread row mapping for
 * {@link ThreadStore}.
 */
public final class RoutineDeskThread {

  private static final String INSERT_DESK_THREAD_SQL =
      """
      INSERT INTO threads
          (id, channel_id, title, visibility, owner_id, client_id, last_seq, last_author_id,
           last_text, last_at, activity, created_at, agent, direct)
      VALUES (?1, ?2, ?3, ?4, ?5, NULL, 0, ?6, '', ?7, ?8, ?9, ?10, ?11)""";

  private RoutineDeskThread() {}

  /** Creates a pinned desk thread for a {@code reuse_thread} routine inside the active write tx. */
  public static String createInTx(
      Sqlite db,
      String channelId,
      String ownerId,
      String agent,
      String routineId,
      String routineSlug,
      String routineName,
      Instant now) {
    Objects.requireNonNull(db, "db");
    var routine = new ThreadStore.RoutineRef(routineId, routineSlug, routineName);
    var streamLog = new StreamLog(db, db.streamListener());
    var cleanTitle = MessagingLimits.requireTitle(routine.name());
    var offered = ChannelAgents.offered(db, channelId);
    var initialAgents =
        agent != null && offered.contains(agent) ? List.of(agent) : List.<String>of();
    var activeAgent = initialAgents.isEmpty() ? null : initialAgents.getFirst();
    var threadId = Ids.newId().toString();
    var draft =
        new ThreadStore.Thread(
            threadId,
            null,
            channelId,
            cleanTitle,
            ThreadStore.Visibility.CHANNEL,
            ownerId,
            List.of(ownerId),
            activeAgent,
            initialAgents,
            ThreadAgents.Direct.OF_A_NEW_THREAD,
            0L,
            null,
            null,
            null,
            null,
            null,
            new ThreadStore.LastMessage(0L, ownerId, "", now),
            0L,
            0L,
            now,
            false,
            null,
            0,
            null,
            routine);
    var audience = StreamLog.Audience.thread(channelId, threadId, null);
    var activity =
        streamLog.appendMoving(
            audience,
            StreamLog.EventType.THREAD_ADDED,
            seq -> MessagingObjects.threadObject(draft.withActivity(seq), false),
            now);
    db.execute(
        INSERT_DESK_THREAD_SQL,
        threadId,
        channelId,
        cleanTitle,
        ThreadStore.Visibility.CHANNEL.wire(),
        ownerId,
        ownerId,
        now,
        activity,
        now,
        activeAgent,
        ThreadAgents.Direct.OF_A_NEW_THREAD.wire());
    for (var i = 0; i < initialAgents.size(); i++) {
      db.execute(
          ThreadAgents.INSERT_THREAD_AGENT_SQL,
          threadId,
          initialAgents.get(i),
          0L,
          now.toEpochMilli() + i);
    }
    db.execute(ThreadStore.INSERT_PARTICIPANT_SQL, threadId, ownerId, activity);
    return threadId;
  }

  /**
   * Emits a shared {@code thread.changed} event for a routine's desk thread inside the write tx.
   */
  public static void announceChangedInTx(Sqlite db, String threadId, Instant now) {
    if (Strings.isBlank(threadId)) {
      return;
    }
    var streamLog = new StreamLog(db, db.streamListener());
    db.queryOne(MessagingAccess.THREAD_SHARED_SQL, RoutineDeskThread::mapThread, threadId)
        .ifPresent(
            thread ->
                ThreadQueue.announceThreadChangedWithQueue(
                    db, streamLog, new MessagingAccess(db), thread, now));
  }

  /**
   * Synchronizes a desk thread's {@code title} and {@code owner_id} after its routine is renamed or
   * reassigned, ensuring the new owner participates and emitting one {@code thread.changed} event.
   */
  public static void syncMetadataInTx(
      Sqlite db, String threadId, String newTitle, String newOwnerId, Instant now) {
    if (Strings.isBlank(threadId)) {
      return;
    }
    var cleanTitle = MessagingLimits.requireTitle(newTitle);
    db.execute(
        "UPDATE threads SET title = ?2, owner_id = ?3 WHERE id = ?1",
        threadId,
        cleanTitle,
        newOwnerId);
    db.execute(
        "INSERT OR IGNORE INTO thread_participants (thread_id, member_id, since)"
            + " VALUES (?1, ?2, ?3)",
        threadId,
        newOwnerId,
        StreamLog.position(db));
    announceChangedInTx(db, threadId, now);
  }

  /**
   * Parses the correlated {@code routine_ref} JSON column into a {@link ThreadStore.RoutineRef}.
   */
  static ThreadStore.RoutineRef parseRoutineRef(String json) {
    if (Strings.isBlank(json)) {
      return null;
    }
    var map = YamlUtil.parseJsonLine(json, MessagingLimits.DETAIL_MAX);
    var id = map.get("id") instanceof String s ? s : null;
    var slug = map.get("slug") instanceof String s ? s : null;
    var name = map.get("name") instanceof String s ? s : null;
    return id != null && slug != null && name != null
        ? new ThreadStore.RoutineRef(id, slug, name)
        : null;
  }

  /** Maps one joined thread query row into {@link ThreadStore.Thread}. */
  static ThreadStore.Thread mapThread(Sqlite.Row row) {
    return new ThreadStore.Thread(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        ThreadStore.Visibility.of(row.text(4)).orElseThrow(),
        row.text(5),
        MessagingAccess.parseParticipants(row.text(12)),
        row.text(14),
        MessagingAccess.parseAgents(row.text(37)),
        ThreadAgents.Direct.of(row.text(15)).orElseThrow(),
        row.integer(16),
        row.text(17),
        row.instant(18),
        row.isNull(19)
            ? null
            : new ThreadStore.OpenAsk(new MessageId(row.text(0), row.integer(19)), row.text(20)),
        ThreadStore.Computer.map(row, 21),
        Task.map(row, 28),
        new ThreadStore.LastMessage(row.integer(6), row.text(7), row.text(8), row.instant(9)),
        row.integer(13),
        row.integer(10),
        row.instant(11),
        row.integer(38) != 0,
        row.text(39),
        (int) row.integer(40),
        row.isNull(41) ? null : row.integer(41) != 0,
        parseRoutineRef(row.text(42)));
  }
}
