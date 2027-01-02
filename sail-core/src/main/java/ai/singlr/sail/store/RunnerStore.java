/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Control-plane store for unified runners ({@code runners}) and their simple scheduler. Every
 * {@code personal_mac} runner belongs strictly to one person and broadcasts exclusively to {@link
 * StreamLog.Audience#personOnly}; every {@code cloud_incus} runner is company-wide ({@link
 * StreamLog.Audience#company}).
 */
public final class RunnerStore {

  public static final String LOCAL_RUNNER_ID = "local";
  public static final String LOCAL_RUNNER_NAME = "This server";
  public static final String LOCAL_RUNNER_KIND = "local_incus";
  public static final int DEFAULT_MAX_COMPUTERS = 16;
  public static final int MAX_PLATFORM_LENGTH = 64;
  public static final int MAX_CAPABILITIES_BYTES = 16 * 1024;
  private static final int MAX_NAME_LENGTH = 128;
  private static final int MAX_COMPUTERS_LIMIT = 1024;

  public enum Kind {
    CLOUD_INCUS("cloud_incus"),
    PERSONAL_MAC("personal_mac");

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

  public enum Status {
    ONLINE("online"),
    OFFLINE("offline"),
    DRAINING("draining");

    private final String wire;

    Status(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Status> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }
  }

  public record Runner(
      String id,
      String name,
      Kind kind,
      String ownerId,
      String os,
      String arch,
      String capabilitiesJson,
      Status status,
      Instant lastSeen,
      int activeComputers,
      int maxComputers,
      String createdBy,
      Instant createdAt,
      Instant revokedAt) {

    public boolean isPersonalMac() {
      return kind == Kind.PERSONAL_MAC;
    }

    Runner withStatus(Status next) {
      return new Runner(
          id,
          name,
          kind,
          ownerId,
          os,
          arch,
          capabilitiesJson,
          next,
          lastSeen,
          activeComputers,
          maxComputers,
          createdBy,
          createdAt,
          revokedAt);
    }

    public Map<String, Object> toObject() {
      var map = new LinkedHashMap<String, Object>();
      map.put("id", id);
      map.put("name", name);
      map.put("kind", kind.wire());
      if (ownerId != null) {
        map.put("owner_id", ownerId);
      }
      map.put("os", os);
      map.put("arch", arch);
      map.put("capabilities_json", capabilitiesJson);
      map.put("status", status.wire());
      if (lastSeen != null) {
        map.put("last_seen", DateTimeUtils.format(lastSeen));
      }
      map.put("active_computers", activeComputers);
      map.put("max_computers", maxComputers);
      map.put("created_by", createdBy);
      map.put("created_at", DateTimeUtils.format(createdAt));
      return map;
    }
  }

  public record Enrolled(Runner runner, String token) {}

  /** Non-gone remote thread computer resolved by container name ({@code project-workspace}). */
  public record AssignedContainer(
      Runner runner, String threadId, String project, String workspace) {
    public boolean revoked() {
      return runner.revokedAt() != null;
    }
  }

  private static final String COLUMNS =
      "id, name, kind, owner_id, os, arch, capabilities_json, status, last_seen,"
          + " active_computers, max_computers, created_by, created_at, revoked_at";

  private static final String INSERT_SQL =
      """
      INSERT INTO runners
          (id, name, kind, owner_id, token_hash, os, arch, capabilities_json, status,
           last_seen, active_computers, max_computers, created_by, created_at, revoked_at)
      VALUES (?1, ?2, ?3, ?4, ?5, '', '', '{}', 'offline', NULL, 0, ?6, ?7, ?8, NULL)""";

  private static final String BY_ID_SQL =
      "SELECT " + COLUMNS + " FROM runners WHERE id = ?1 AND revoked_at IS NULL";

  private static final String BY_ANY_ID_SQL = "SELECT " + COLUMNS + " FROM runners WHERE id = ?1";

  private static final String AUTH_SQL =
      "SELECT " + COLUMNS + " FROM runners WHERE token_hash = ?1 AND revoked_at IS NULL";

  private static final String VISIBLE_SQL =
      "SELECT "
          + COLUMNS
          + " FROM runners"
          + " WHERE revoked_at IS NULL"
          + "   AND (kind = 'cloud_incus' OR (kind = 'personal_mac' AND owner_id = ?1))"
          + " ORDER BY created_at ASC, id ASC";

  private static final String PICK_CLOUD_SQL =
      "SELECT "
          + COLUMNS
          + " FROM runners"
          + " WHERE kind = 'cloud_incus'"
          + "   AND status = 'online'"
          + "   AND revoked_at IS NULL"
          + "   AND active_computers < max_computers"
          + " ORDER BY active_computers ASC, id ASC"
          + " LIMIT 1";

  private static final String MARK_ONLINE_SQL =
      """
      UPDATE runners
      SET status = CASE WHEN status = 'draining' THEN 'draining' ELSE 'online' END,
          last_seen = ?2,
          os = ?3,
          arch = ?4,
          capabilities_json = ?5,
          active_computers = ?6
      WHERE id = ?1 AND revoked_at IS NULL""";

  private static final String HEARTBEAT_SQL =
      """
      UPDATE runners
      SET last_seen = ?2,
          active_computers = ?3,
          capabilities_json = COALESCE(?4, capabilities_json)
      WHERE id = ?1 AND revoked_at IS NULL""";

  private static final String MARK_OFFLINE_SQL =
      "UPDATE runners SET status = 'offline'"
          + " WHERE id = ?1 AND revoked_at IS NULL AND status = 'online'";

  private static final String MARK_DRAINING_SQL =
      "UPDATE runners SET status = 'draining'"
          + " WHERE id = ?1 AND revoked_at IS NULL AND status <> 'draining'";

  private static final String REVOKE_SQL =
      "UPDATE runners SET revoked_at = ?2, status = 'offline'"
          + " WHERE id = ?1 AND revoked_at IS NULL";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final InstantSource clock;

  public RunnerStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  public Positioned<Enrolled> enroll(
      String name, Kind kind, String ownerId, Integer maxComputers, String createdBy) {
    var trimmedName = requireName(name);
    Objects.requireNonNull(kind, "kind");
    Strings.requireNonBlank(createdBy, "createdBy");
    if (kind == Kind.PERSONAL_MAC && Strings.isBlank(ownerId)) {
      throw new IllegalArgumentException("Personal Mac runner requires an owner.");
    }
    if (kind == Kind.CLOUD_INCUS && ownerId != null) {
      throw new IllegalArgumentException("Cloud Incus runner must not have an owner.");
    }
    var limit = maxComputers == null ? DEFAULT_MAX_COMPUTERS : maxComputers;
    if (limit < 1 || limit > MAX_COMPUTERS_LIMIT) {
      throw FieldsRefused.of(
          "max_computers",
          "max_computers must be between 1 and " + MAX_COMPUTERS_LIMIT + ".",
          "Enter a whole number between 1 and "
              + MAX_COMPUTERS_LIMIT
              + " (default is "
              + DEFAULT_MAX_COMPUTERS
              + ").");
    }
    var id = "run_" + Ids.newId().toString().replace("-", "");
    var token = Secrets.mint("sail_run");
    var hash = Secrets.hash(token);
    return db.transaction(
        () -> {
          var now = clock.instant();
          db.execute(
              INSERT_SQL, id, trimmedName, kind.wire(), ownerId, hash, limit, createdBy, now);
          var runner = db.queryOne(BY_ID_SQL, RunnerStore::map, id).orElseThrow();
          streamLog.append(
              audienceOf(runner), StreamLog.EventType.RUNNER_CHANGED, runner.toObject(), now);
          return new Positioned<>(new Enrolled(runner, token), streamLog.position());
        });
  }

  public Optional<Runner> authenticate(String rawToken) {
    if (Strings.isBlank(rawToken)) {
      return Optional.empty();
    }
    var hash = Secrets.hash(rawToken);
    return db.read(() -> db.queryOne(AUTH_SQL, RunnerStore::map, hash));
  }

  public Optional<Runner> findById(String id) {
    if (Strings.isBlank(id)) {
      return Optional.empty();
    }
    return db.read(() -> db.queryOne(BY_ID_SQL, RunnerStore::map, id));
  }

  /**
   * Lists unrevoked runners visible to {@code callerPersonId}: all {@code cloud_incus} runners plus
   * only {@code callerPersonId}'s own {@code personal_mac} runners.
   */
  public Positioned<List<Runner>> listVisible(String callerPersonId) {
    MessagingLimits.requirePersonId(callerPersonId, "Person id");
    return db.read(
        () ->
            new Positioned<>(
                db.query(VISIBLE_SQL, RunnerStore::map, callerPersonId), streamLog.position()));
  }

  /** Counts active (starting or running) sandboxes hosted on the local control-plane box. */
  public int countActiveLocalComputers() {
    return db.read(
            () ->
                db.queryOne(
                        "SELECT COUNT(*) FROM thread_computers"
                            + " WHERE state IN ('starting', 'running') AND runner_id IS NULL",
                        row -> row.integer(0))
                    .orElse(0L))
        .intValue();
  }

  public Optional<Runner> markOnline(
      String id, String os, String arch, String capabilitiesJson, int activeComputers) {
    Strings.requireNonBlank(id, "Runner id");
    var safeOs = validatePlatformField(os, "os");
    var safeArch = validatePlatformField(arch, "arch");
    var safeCaps = validateCapabilitiesJson(capabilitiesJson, false);
    var safeActive = Math.max(0, activeComputers);
    return db.transaction(
        () -> {
          var now = clock.instant();
          db.execute(MARK_ONLINE_SQL, id, now, safeOs, safeArch, safeCaps, safeActive);
          if (db.changes() == 0) {
            return Optional.empty();
          }
          var updated = db.queryOne(BY_ID_SQL, RunnerStore::map, id).orElseThrow();
          streamLog.append(
              audienceOf(updated), StreamLog.EventType.RUNNER_CHANGED, updated.toObject(), now);
          return Optional.of(updated);
        });
  }

  public Optional<Runner> heartbeat(String id, int activeComputers, String capabilitiesJson) {
    Strings.requireNonBlank(id, "Runner id");
    var safeCaps = validateCapabilitiesJson(capabilitiesJson, true);
    var safeActive = Math.max(0, activeComputers);
    return db.transaction(
        () -> {
          var before = db.queryOne(BY_ID_SQL, RunnerStore::map, id);
          if (before.isEmpty()) {
            return Optional.empty();
          }
          var now = clock.instant();
          db.execute(HEARTBEAT_SQL, id, now, safeActive, safeCaps);
          var updated = db.queryOne(BY_ID_SQL, RunnerStore::map, id).orElseThrow();
          var changed =
              before.get().activeComputers() != updated.activeComputers()
                  || !before.get().capabilitiesJson().equals(updated.capabilitiesJson());
          if (changed) {
            streamLog.append(
                audienceOf(updated), StreamLog.EventType.RUNNER_CHANGED, updated.toObject(), now);
          }
          return Optional.of(updated);
        });
  }

  public Optional<Runner> markOffline(String id) {
    if (Strings.isBlank(id)) {
      return Optional.empty();
    }
    return db.transaction(
        () -> {
          db.execute(MARK_OFFLINE_SQL, id);
          if (db.changes() == 0) {
            return Optional.empty();
          }
          var updated = db.queryOne(BY_ID_SQL, RunnerStore::map, id).orElseThrow();
          streamLog.append(
              audienceOf(updated),
              StreamLog.EventType.RUNNER_CHANGED,
              updated.toObject(),
              clock.instant());
          return Optional.of(updated);
        });
  }

  public Optional<Runner> markDraining(String id) {
    if (Strings.isBlank(id)) {
      return Optional.empty();
    }
    return db.transaction(
        () -> {
          db.execute(MARK_DRAINING_SQL, id);
          if (db.changes() == 0) {
            return Optional.empty();
          }
          var updated = db.queryOne(BY_ID_SQL, RunnerStore::map, id).orElseThrow();
          streamLog.append(
              audienceOf(updated),
              StreamLog.EventType.RUNNER_CHANGED,
              updated.toObject(),
              clock.instant());
          return Optional.of(updated);
        });
  }

  public void markAllOffline() {
    db.transaction(
        () -> {
          var online =
              db.query(
                  "SELECT "
                      + COLUMNS
                      + " FROM runners WHERE revoked_at IS NULL AND status = 'online'",
                  RunnerStore::map);
          if (online.isEmpty()) {
            return;
          }
          var now = clock.instant();
          db.execute("UPDATE runners SET status = 'offline' WHERE status = 'online'");
          for (var runner : online) {
            var offline = runner.withStatus(Status.OFFLINE);
            streamLog.append(
                audienceOf(offline), StreamLog.EventType.RUNNER_CHANGED, offline.toObject(), now);
          }
        });
  }

  public Optional<Positioned<Runner>> revoke(String id) {
    if (Strings.isBlank(id)) {
      return Optional.empty();
    }
    return db.transaction(
        () -> {
          var existing = db.queryOne(BY_ID_SQL, RunnerStore::map, id);
          if (existing.isEmpty()) {
            return Optional.empty();
          }
          var now = clock.instant();
          db.execute(REVOKE_SQL, id, now);
          var runner = existing.get();
          streamLog.append(
              audienceOf(runner),
              StreamLog.EventType.RUNNER_REMOVED,
              Map.of("id", runner.id()),
              now);
          return Optional.of(new Positioned<>(runner, streamLog.position()));
        });
  }

  /**
   * Boring scheduler: picks an online unrevoked {@code cloud_incus} runner with spare capacity,
   * ordered by {@code active_computers ASC, id ASC}. Empty when no remote cloud runner is ready,
   * allowing seamless fallback to local box Incus.
   */
  public Optional<Runner> pickCloudRunner() {
    return db.read(() -> db.queryOne(PICK_CLOUD_SQL, RunnerStore::map));
  }

  public Optional<String> runnerOfThread(String threadId) {
    if (Strings.isBlank(threadId)) {
      return Optional.empty();
    }
    return db.read(
        () ->
            db.queryOne(
                    "SELECT runner_id FROM thread_computers"
                        + " WHERE thread_id = ?1 AND runner_id IS NOT NULL",
                    row -> row.text(0),
                    threadId)
                .filter(id -> !id.isBlank()));
  }

  /**
   * Lists every unrevoked runner across the box (both {@code cloud_incus} and {@code
   * personal_mac}).
   */
  public List<Runner> listAllActive() {
    return db.read(
        () ->
            db.query(
                "SELECT " + COLUMNS + " FROM runners WHERE revoked_at IS NULL ORDER BY id ASC",
                RunnerStore::map));
  }

  /**
   * Resolves {@code runnerId} when unrevoked and usable by {@code personId} ({@code cloud_incus} is
   * company-wide; {@code personal_mac} is visible and usable strictly by its owner, returning
   * not-found to everyone else including admins).
   */
  public Runner requireUsableBy(String personId, String runnerId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(runnerId, "runner_id");
    var found =
        findById(runnerId)
            .orElseThrow(
                () ->
                    MessagingNotFoundException.runner()
                        .withField("runner_id", "Choose an online host from Compute."));
    if (found.isPersonalMac() && !personId.equals(found.ownerId())) {
      throw MessagingNotFoundException.runner()
          .withField("runner_id", "Choose an online host from Compute.");
    }
    return found;
  }

  public void assignRunner(String threadId, String runnerId) {
    MessagingLimits.requireThreadId(threadId);
    db.execute(
        "UPDATE thread_computers SET runner_id = ?2 WHERE thread_id = ?1", threadId, runnerId);
  }

  /**
   * Resolves the active remote runner holding {@code containerName} ({@code project} for {@code
   * main}, else {@code project-workspace}) among non-gone remote thread computers.
   */
  public Optional<AssignedContainer> findAssignedByContainer(String containerName) {
    if (Strings.isBlank(containerName)) {
      return Optional.empty();
    }
    return db.read(
        () -> {
          var rows =
              db.query(
                  "SELECT h.thread_id, h.project, h.workspace, h.runner_id"
                      + " FROM thread_computers h"
                      + " WHERE h.state <> 'gone' AND h.runner_id IS NOT NULL",
                  row -> new String[] {row.text(0), row.text(1), row.text(2), row.text(3)});
          for (var r : rows) {
            var expected = "main".equals(r[2]) ? r[1] : r[1] + "-" + r[2];
            if (containerName.equals(expected)) {
              var runner = db.queryOne(BY_ANY_ID_SQL, RunnerStore::map, r[3]);
              if (runner.isPresent()) {
                return Optional.of(new AssignedContainer(runner.get(), r[0], r[1], r[2]));
              }
            }
          }
          return Optional.empty();
        });
  }

  public void clearRunner(String threadId) {
    MessagingLimits.requireThreadId(threadId);
    db.execute("UPDATE thread_computers SET runner_id = NULL WHERE thread_id = ?1", threadId);
  }

  public Optional<String> threadOwner(String threadId) {
    if (Strings.isBlank(threadId)) {
      return Optional.empty();
    }
    return db.read(
        () ->
            db.queryOne(
                "SELECT owner_id FROM threads WHERE id = ?1", row -> row.text(0), threadId));
  }

  public Optional<ThreadAgents.Direct> threadDirect(String threadId) {
    if (Strings.isBlank(threadId)) {
      return Optional.empty();
    }
    return db.read(
        () ->
            db.queryOne("SELECT direct FROM threads WHERE id = ?1", row -> row.text(0), threadId)
                .flatMap(ThreadAgents.Direct::of));
  }

  public static StreamLog.Audience audienceOf(Runner runner) {
    Objects.requireNonNull(runner, "runner");
    return runner.isPersonalMac()
        ? StreamLog.Audience.personOnly(runner.ownerId())
        : StreamLog.Audience.company();
  }

  public static String validatePlatformField(String raw, String field) {
    var trimmed = raw == null ? "" : raw.strip();
    if (trimmed.length() > MAX_PLATFORM_LENGTH) {
      throw new IllegalArgumentException(
          "Runner " + field + " must not exceed " + MAX_PLATFORM_LENGTH + " characters.");
    }
    return trimmed;
  }

  public static String validateCapabilitiesJson(String raw, boolean allowNull) {
    if (raw == null) {
      return allowNull ? null : "{}";
    }
    var trimmed = raw.strip();
    if (trimmed.isEmpty()) {
      return allowNull ? null : "{}";
    }
    if (trimmed.getBytes(StandardCharsets.UTF_8).length > MAX_CAPABILITIES_BYTES) {
      throw new IllegalArgumentException(
          "Runner capabilities_json must not exceed " + MAX_CAPABILITIES_BYTES + " bytes.");
    }
    var parsed = YamlUtil.parseJsonLine(trimmed, MAX_CAPABILITIES_BYTES);
    var normalized = YamlUtil.dumpJson(parsed);
    if (normalized.getBytes(StandardCharsets.UTF_8).length > MAX_CAPABILITIES_BYTES) {
      throw new IllegalArgumentException(
          "Runner capabilities_json must not exceed " + MAX_CAPABILITIES_BYTES + " bytes.");
    }
    return normalized;
  }

  private static String requireName(String name) {
    var trimmed = name == null ? "" : name.strip();
    if (trimmed.isEmpty()) {
      throw FieldsRefused.of(
          "name",
          "Runner name is required.",
          "Enter a runner name of 1 to " + MAX_NAME_LENGTH + " characters.");
    }
    if (trimmed.length() > MAX_NAME_LENGTH) {
      throw FieldsRefused.of(
          "name",
          "Runner name must not exceed " + MAX_NAME_LENGTH + " characters.",
          "Keep runner name to at most " + MAX_NAME_LENGTH + " characters.");
    }
    return trimmed;
  }

  private static Runner map(Sqlite.Row row) {
    return new Runner(
        row.text(0),
        row.text(1),
        Kind.of(row.text(2)).orElseThrow(),
        row.text(3),
        row.text(4),
        row.text(5),
        row.text(6),
        Status.of(row.text(7)).orElseThrow(),
        row.isNull(8) ? null : row.instant(8),
        (int) row.integer(9),
        (int) row.integer(10),
        row.text(11),
        row.instant(12),
        row.isNull(13) ? null : row.instant(13));
  }
}
