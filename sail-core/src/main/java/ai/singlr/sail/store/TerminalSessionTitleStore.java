/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.engine.NameValidator;
import java.time.InstantSource;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;

/**
 * Per-thread user-assigned display titles for terminal sessions ({@code terminal_session_titles}).
 * Keyed by {@code (thread_id, session_name) WITHOUT ROWID} so single-thread and batched multi-
 * thread reads are PK prefix lookups with zero table scans.
 */
public final class TerminalSessionTitleStore {

  /** Maximum length of a user-assigned terminal session title. */
  public static final int TITLE_MAX = 64;

  private static final int BATCH_SIZE = 500;

  private static final String EXISTING_TITLE_SQL =
      "SELECT title FROM terminal_session_titles WHERE thread_id = ?1 AND session_name = ?2";

  private static final String SET_SQL =
      """
      INSERT INTO terminal_session_titles (thread_id, session_name, title, updated_at)
      VALUES (?1, ?2, ?3, ?4)
      ON CONFLICT (thread_id, session_name) DO UPDATE SET
          title = excluded.title,
          updated_at = excluded.updated_at""";

  private static final String CLEAR_SQL =
      "DELETE FROM terminal_session_titles WHERE thread_id = ?1 AND session_name = ?2";

  private static final String FOR_THREAD_SQL =
      "SELECT session_name, title FROM terminal_session_titles WHERE thread_id = ?1";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final InstantSource clock;

  public TerminalSessionTitleStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /**
   * Validates and trims a terminal session title (1–64 printable characters, no ISO control
   * characters).
   */
  public static String validateTitle(String raw) {
    if (raw == null) {
      throw new IllegalArgumentException(
          "Terminal session title must be between 1 and " + TITLE_MAX + " characters.");
    }
    for (var i = 0; i < raw.length(); i++) {
      if (Character.isISOControl(raw.charAt(i))) {
        throw new IllegalArgumentException(
            "Terminal session title must not contain control characters.");
      }
    }
    var trimmed = raw.strip();
    if (trimmed.isEmpty() || trimmed.length() > TITLE_MAX) {
      throw new IllegalArgumentException(
          "Terminal session title must be between 1 and " + TITLE_MAX + " characters.");
    }
    return trimmed;
  }

  /**
   * Persists a validated user-given title for {@code sessionName} in {@code threadId} and appends a
   * person-only {@code terminal.sessions.changed} event when the stored title changed.
   */
  public Positioned<String> setTitle(
      String ownerId, String threadId, String sessionName, String rawTitle) {
    MessagingLimits.requirePersonId(ownerId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    NameValidator.requireValidSessionName(sessionName);
    var trimmed = validateTitle(rawTitle);
    return db.transaction(
        () -> {
          var existing =
              db.queryOne(EXISTING_TITLE_SQL, row -> row.text(0), threadId, sessionName)
                  .orElse(null);
          if (!trimmed.equals(existing)) {
            var now = clock.instant();
            db.execute(SET_SQL, threadId, sessionName, trimmed, now);
            streamLog.append(
                StreamLog.Audience.personOnly(ownerId),
                StreamLog.EventType.TERMINAL_SESSIONS_CHANGED,
                Map.of("thread_id", threadId),
                now);
          }
          return new Positioned<>(trimmed, streamLog.position());
        });
  }

  /**
   * Clears any user-given title for {@code sessionName} in {@code threadId} and appends a
   * person-only {@code terminal.sessions.changed} event when a title was removed.
   */
  public long clearTitle(String ownerId, String threadId, String sessionName) {
    MessagingLimits.requirePersonId(ownerId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    NameValidator.requireValidSessionName(sessionName);
    return db.transaction(
        () -> {
          db.execute(CLEAR_SQL, threadId, sessionName);
          if (db.changes() > 0) {
            streamLog.append(
                StreamLog.Audience.personOnly(ownerId),
                StreamLog.EventType.TERMINAL_SESSIONS_CHANGED,
                Map.of("thread_id", threadId),
                clock.instant());
          }
          return streamLog.position();
        });
  }

  /**
   * Appends a person-only {@code terminal.sessions.changed} event for {@code ownerId} naming {@code
   * threadId} (e.g., after opening a new terminal session), returning the new stream position.
   */
  public long notifySessionsChanged(String ownerId, String threadId) {
    MessagingLimits.requirePersonId(ownerId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.transaction(
        () ->
            streamLog.append(
                StreamLog.Audience.personOnly(ownerId),
                StreamLog.EventType.TERMINAL_SESSIONS_CHANGED,
                Map.of("thread_id", threadId),
                clock.instant()));
  }

  /**
   * Appends a person-only {@code terminal.sessions.changed} event for {@code ownerId} naming {@code
   * threadId} using {@code db}'s registered stream listener, returning the new stream position.
   */
  public static long notifySessionsChanged(
      Sqlite db, String ownerId, String threadId, InstantSource clock) {
    return new TerminalSessionTitleStore(db, new StreamLog(db, db.streamListener()), clock)
        .notifySessionsChanged(ownerId, threadId);
  }

  /** User-given titles for terminal sessions of {@code threadId}, keyed by session name. */
  public Map<String, String> titlesForThread(String threadId) {
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () -> {
          var titles = new LinkedHashMap<String, String>();
          db.query(
              FOR_THREAD_SQL,
              row -> {
                titles.put(row.text(0), row.text(1));
                return Boolean.TRUE;
              },
              threadId);
          return titles;
        });
  }

  /**
   * Batch-reads user-given terminal session titles across {@code threadIds} using PK lookup queries
   * chunked at {@value #BATCH_SIZE} ids inside one read transaction, returning {@code threadId ->
   * (sessionName -> title)}.
   */
  public Map<String, Map<String, String>> titlesForThreads(Collection<String> threadIds) {
    if (threadIds.isEmpty()) {
      return Map.of();
    }
    var unique = List.copyOf(new LinkedHashSet<>(threadIds));
    return db.read(
        () -> {
          var byThread = new LinkedHashMap<String, Map<String, String>>();
          for (var start = 0; start < unique.size(); start += BATCH_SIZE) {
            var chunk = unique.subList(start, Math.min(start + BATCH_SIZE, unique.size()));
            var placeholders = chunk.stream().map(ignored -> "?").collect(Collectors.joining(", "));
            var sql =
                "SELECT thread_id, session_name, title FROM terminal_session_titles"
                    + " WHERE thread_id IN ("
                    + placeholders
                    + ")";
            db.query(
                sql,
                row -> {
                  byThread
                      .computeIfAbsent(row.text(0), ignored -> new LinkedHashMap<>())
                      .put(row.text(1), row.text(2));
                  return Boolean.TRUE;
                },
                chunk.toArray());
          }
          return byThread;
        });
  }
}
