/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Persistence for thread computer checkpoints ({@code thread_checkpoints}), pairing each ZFS
 * snapshot with its metadata, kind and optional git commit SHA.
 */
public final class CheckpointStore {

  public static final int MAX_MANUAL = 50;
  public static final int MAX_AUTO_PRE_TURN = 20;
  public static final int MAX_PRE_RESTORE = 20;
  public static final int MAX_LABEL_LENGTH = 200;

  public enum Kind {
    MANUAL("manual"),
    AUTO_PRE_TURN("auto_pre_turn"),
    PRE_RESTORE("pre_restore");

    private final String wire;

    Kind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Kind> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }
  }

  public record Checkpoint(
      String id,
      String threadId,
      String snapshotName,
      Kind kind,
      String label,
      String gitHead,
      String turnId,
      String createdBy,
      Instant createdAt) {

    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      map.put("id", id);
      map.put("thread_id", threadId);
      map.put("snapshot_name", snapshotName);
      map.put("kind", kind.wire());
      map.put("label", label);
      if (gitHead != null) {
        map.put("git_head", gitHead);
      }
      if (turnId != null) {
        map.put("turn_id", turnId);
      }
      map.put("created_by", createdBy);
      map.put("created_at", DateTimeUtils.format(createdAt));
      return map;
    }
  }

  private static final String SELECT =
      """
      SELECT id, thread_id, snapshot_name, kind, label, git_head, turn_id, created_by, created_at
      FROM thread_checkpoints""";

  private final Sqlite db;
  private final InstantSource clock;

  public CheckpointStore(Sqlite db, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  public List<Checkpoint> list(String threadId) {
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () ->
            db.query(
                SELECT + " WHERE thread_id = ?1 ORDER BY created_at DESC, id DESC",
                CheckpointStore::map,
                threadId));
  }

  public Optional<Checkpoint> find(String threadId, String id) {
    MessagingLimits.requireThreadId(threadId);
    if (Strings.isBlank(id)) {
      return Optional.empty();
    }
    return db.read(
        () ->
            db.queryOne(
                SELECT + " WHERE thread_id = ?1 AND id = ?2", CheckpointStore::map, threadId, id));
  }

  public int countByKind(String threadId, Kind kind) {
    MessagingLimits.requireThreadId(threadId);
    Objects.requireNonNull(kind, "kind");
    return db.read(
        () ->
            db.queryOne(
                    "SELECT COUNT(*) FROM thread_checkpoints WHERE thread_id = ?1 AND kind = ?2",
                    row -> (int) row.integer(0),
                    threadId,
                    kind.wire())
                .orElse(0));
  }

  public Checkpoint insert(
      String threadId,
      String snapshotName,
      Kind kind,
      String label,
      String gitHead,
      String turnId,
      String createdBy) {
    MessagingLimits.requireThreadId(threadId);
    Strings.requireNonBlank(snapshotName, "Snapshot name");
    Objects.requireNonNull(kind, "kind");
    MessagingLimits.requirePersonId(createdBy, "Created by");
    var cleanLabel = label == null ? "" : label.strip();
    if (cleanLabel.length() > MAX_LABEL_LENGTH) {
      throw new IllegalArgumentException(
          "Checkpoint label must be at most " + MAX_LABEL_LENGTH + " characters.");
    }
    var id = "cp_" + Ids.newId();
    var now = clock.instant();
    db.execute(
        """
        INSERT INTO thread_checkpoints
            (id, thread_id, snapshot_name, kind, label, git_head, turn_id, created_by, created_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)""",
        id,
        threadId,
        snapshotName,
        kind.wire(),
        cleanLabel,
        Strings.isBlank(gitHead) ? null : gitHead.strip(),
        Strings.isBlank(turnId) ? null : turnId.strip(),
        createdBy,
        now);
    return new Checkpoint(
        id,
        threadId,
        snapshotName,
        kind,
        cleanLabel,
        Strings.isBlank(gitHead) ? null : gitHead.strip(),
        Strings.isBlank(turnId) ? null : turnId.strip(),
        createdBy,
        now);
  }

  public boolean delete(String threadId, String id) {
    MessagingLimits.requireThreadId(threadId);
    if (Strings.isBlank(id)) {
      return false;
    }
    return db.queryOne(
            "DELETE FROM thread_checkpoints WHERE thread_id = ?1 AND id = ?2 RETURNING id",
            row -> row.text(0),
            threadId,
            id)
        .isPresent();
  }

  /**
   * Checkpoints of {@code kind} in {@code threadId} beyond the newest {@code maxKeep}, ordered
   * oldest first so pruning removes the oldest snapshots first.
   */
  public List<Checkpoint> oldestExcess(String threadId, Kind kind, int maxKeep) {
    MessagingLimits.requireThreadId(threadId);
    Objects.requireNonNull(kind, "kind");
    return db.read(
            () ->
                db.query(
                    SELECT
                        + " WHERE thread_id = ?1 AND kind = ?2"
                        + " ORDER BY created_at DESC, id DESC LIMIT -1 OFFSET ?3",
                    CheckpointStore::map,
                    threadId,
                    kind.wire(),
                    Math.max(0, maxKeep)))
        .reversed();
  }

  private static Checkpoint map(Sqlite.Row row) {
    return new Checkpoint(
        row.text(0),
        row.text(1),
        row.text(2),
        Kind.of(row.text(3)).orElseThrow(),
        row.text(4),
        row.text(5),
        row.text(6),
        row.text(7),
        row.instant(8));
  }
}
