/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * Persisted JSON state store for sandboxed interactive HTML widgets ({@link
 * ArtifactKinds.Kind#WIDGET}): supports optimistic concurrency via {@code expected_version}, full
 * state replacement and RFC 7396 JSON Merge Patch, a hard {@value #MAX_STATE_BYTES}-byte UTF-8
 * state cap, strict artifact visibility enforcement, and atomic scope-safe {@link
 * StreamLog.EventType#WIDGET_STATE_CHANGED} event emission.
 */
public final class WidgetStateStore {

  /** Hard serialized UTF-8 byte cap for a widget's JSON state document (1 MiB). */
  public static final int MAX_STATE_BYTES = 1024 * 1024;

  /** Maximum JSON nesting depth allowed in widget state or RFC 7396 merge patches. */
  private static final int MAX_JSON_DEPTH = 32;

  public record WidgetState(
      String artifactId,
      long version,
      Map<String, Object> state,
      String updatedBy,
      Instant updatedAt) {

    public Map<String, Object> toWire() {
      var out = new LinkedHashMap<String, Object>();
      out.put("artifact_id", artifactId);
      out.put("version", version);
      out.put("state", state);
      out.put("updated_by", updatedBy);
      out.put("updated_at", DateTimeUtils.format(updatedAt));
      return out;
    }
  }

  /** Thrown when {@code expected_version} does not match the current stored widget version. */
  public static final class VersionConflictException extends MessagingConflictException {
    private final WidgetState current;

    public VersionConflictException(WidgetState current) {
      super(
          "Widget state version conflict: expected a different version (current is "
              + current.version()
              + ").");
      this.current = Objects.requireNonNull(current, "current");
    }

    public WidgetState current() {
      return current;
    }
  }

  /** Thrown when serialized widget state exceeds {@value #MAX_STATE_BYTES} UTF-8 bytes. */
  public static final class StateTooLargeException extends IllegalArgumentException {
    public StateTooLargeException() {
      super("Widget state exceeds the 1 MiB limit.");
    }
  }

  private record RawState(long version, String stateJson, String updatedBy, Instant updatedAt) {}

  private final Sqlite db;
  private final ArtifactStore artifacts;
  private final StreamLog streamLog;
  private final InstantSource clock;

  public WidgetStateStore(
      Sqlite db, ArtifactStore artifacts, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.artifacts = Objects.requireNonNull(artifacts, "artifacts");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Reads the current state of widget {@code artifactId} if visible to {@code personId}. */
  public Positioned<WidgetState> get(String personId, String artifactId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    if (Strings.isBlank(artifactId)) {
      throw MessagingNotFoundException.artifact();
    }
    var id = artifactId.strip();
    return db.read(
        () -> {
          var artifact = artifacts.requireVisible(personId, id).value();
          requireWidget(artifact);
          var state = loadOrDefault(artifact);
          return new Positioned<>(state, streamLog.position());
        });
  }

  /**
   * Replaces ({@code replacementState}) or RFC 7396 merge-patches ({@code mergePatch}) the state of
   * widget {@code artifactId}, optionally enforcing {@code expectedVersion}.
   */
  public Positioned<WidgetState> put(
      String personId,
      String artifactId,
      Long expectedVersion,
      Map<String, Object> replacementState,
      Map<String, Object> mergePatch) {
    MessagingLimits.requirePersonId(personId, "Person id");
    if (Strings.isBlank(artifactId)) {
      throw MessagingNotFoundException.artifact();
    }
    if ((replacementState == null) == (mergePatch == null)) {
      throw new IllegalArgumentException(
          "Widget state update must provide exactly one of 'state' or 'patch'.");
    }
    if (expectedVersion != null && expectedVersion < 0L) {
      throw new IllegalArgumentException("expected_version must be non-negative.");
    }
    var id = artifactId.strip();
    return db.transaction(
        () -> {
          var artifact = artifacts.requireVisible(personId, id).value();
          requireWidget(artifact);
          var current = loadOrDefault(artifact);
          if (expectedVersion != null && expectedVersion != current.version()) {
            throw new VersionConflictException(current);
          }
          var nextState =
              replacementState != null
                  ? copyJsonObject(replacementState, 0)
                  : applyMergePatch(current.state(), mergePatch, 0);
          return persistAndEmit(artifact, current.version() + 1L, nextState, personId);
        });
  }

  /**
   * Validates that {@code raw} is a JSON-safe object (string keys, finite numbers, max depth 32)
   * and returns a defensive copy.
   */
  public static Map<String, Object> validateJsonObject(Map<?, ?> raw) {
    return raw == null ? null : copyJsonObject(raw, 0);
  }

  /**
   * Validates that {@code state} respects the JSON depth, finite-number, and {@value
   * #MAX_STATE_BYTES}-byte UTF-8 caps before performing any side effects.
   */
  public static void validateState(Map<String, Object> state) {
    if (state != null) {
      serializeAndBound(copyJsonObject(state, 0));
    }
  }

  /**
   * Initializes widget state on first publish or resets it when updating an existing widget with
   * {@code resetIfPresent = true}.
   */
  public Positioned<WidgetState> initializeOrReset(
      String personId,
      String artifactId,
      Map<String, Object> initialState,
      boolean resetIfPresent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    if (Strings.isBlank(artifactId)) {
      throw MessagingNotFoundException.artifact();
    }
    var id = artifactId.strip();
    var targetState =
        initialState == null ? Map.<String, Object>of() : copyJsonObject(initialState, 0);
    return db.transaction(
        () -> {
          var artifact = artifacts.requireVisible(personId, id).value();
          requireWidget(artifact);
          return initializeOrResetInTx(artifact, personId, targetState, resetIfPresent);
        });
  }

  Positioned<WidgetState> initializeOrResetInTx(
      ArtifactStore.Artifact artifact,
      String personId,
      Map<String, Object> initialState,
      boolean resetIfPresent) {
    var targetState =
        initialState == null ? Map.<String, Object>of() : copyJsonObject(initialState, 0);
    var existing = findRawState(artifact.id());
    if (existing != null && !resetIfPresent) {
      return new Positioned<>(toWidgetState(artifact.id(), existing), streamLog.position());
    }
    var nextVersion = existing == null ? 1L : existing.version() + 1L;
    return persistAndEmit(artifact, nextVersion, targetState, personId);
  }

  private Positioned<WidgetState> persistAndEmit(
      ArtifactStore.Artifact artifact,
      long nextVersion,
      Map<String, Object> nextState,
      String updatedBy) {
    var json = serializeAndBound(nextState);
    var now = clock.instant();
    db.execute(
        """
        INSERT INTO widget_states (artifact_id, version, state_json, updated_by, updated_at)
        VALUES (?1, ?2, ?3, ?4, ?5)
        ON CONFLICT(artifact_id) DO UPDATE SET
            version = excluded.version,
            state_json = excluded.state_json,
            updated_by = excluded.updated_by,
            updated_at = excluded.updated_at
        """,
        artifact.id(),
        nextVersion,
        json,
        updatedBy,
        now.toEpochMilli());
    var saved = new WidgetState(artifact.id(), nextVersion, nextState, updatedBy, now);
    var seq = emitStateChanged(artifact, saved, now);
    return new Positioned<>(saved, seq);
  }

  private long emitStateChanged(ArtifactStore.Artifact artifact, WidgetState saved, Instant now) {
    var audience = ArtifactEvents.audienceForArtifact(db, artifact);
    var payload = new LinkedHashMap<String, Object>();
    payload.put("artifact_id", artifact.id());
    if (artifact.channelId() != null && artifact.scope() != ArtifactKinds.Scope.COMPANY) {
      payload.put("channel_id", artifact.channelId());
    }
    if (artifact.threadId() != null
        && (artifact.scope() == ArtifactKinds.Scope.THREAD
            || artifact.scope() == ArtifactKinds.Scope.PERSON)) {
      payload.put("thread_id", artifact.threadId());
    }
    payload.put("version", saved.version());
    payload.put("state", saved.state());
    payload.put("updated_by", saved.updatedBy());
    payload.put("updated_at", DateTimeUtils.format(saved.updatedAt()));
    return streamLog.append(audience, StreamLog.EventType.WIDGET_STATE_CHANGED, payload, now);
  }

  private WidgetState loadOrDefault(ArtifactStore.Artifact artifact) {
    var raw = findRawState(artifact.id());
    if (raw == null) {
      return new WidgetState(
          artifact.id(), 0L, Map.of(), artifact.createdBy(), artifact.updatedAt());
    }
    return toWidgetState(artifact.id(), raw);
  }

  private RawState findRawState(String artifactId) {
    return db.queryOne(
            "SELECT version, state_json, updated_by, updated_at FROM widget_states"
                + " WHERE artifact_id = ?1",
            row ->
                new RawState(
                    row.integer(0), row.text(1), row.text(2), Instant.ofEpochMilli(row.integer(3))),
            artifactId)
        .orElse(null);
  }

  private static WidgetState toWidgetState(String artifactId, RawState raw) {
    var parsed =
        Strings.isBlank(raw.stateJson())
            ? Map.<String, Object>of()
            : YamlUtil.parseMap(raw.stateJson());
    return new WidgetState(artifactId, raw.version(), parsed, raw.updatedBy(), raw.updatedAt());
  }

  private static void requireWidget(ArtifactStore.Artifact artifact) {
    if (artifact.kind() != ArtifactKinds.Kind.WIDGET) {
      throw new IllegalArgumentException("Artifact '" + artifact.id() + "' is not a widget.");
    }
  }

  private static String serializeAndBound(Map<String, Object> state) {
    var json = YamlUtil.dumpJson(state);
    if (json.getBytes(StandardCharsets.UTF_8).length > MAX_STATE_BYTES) {
      throw new StateTooLargeException();
    }
    return json;
  }

  /** RFC 7396 JSON Merge Patch over JSON object maps with bounded recursion depth. */
  @SuppressWarnings("unchecked")
  static Map<String, Object> applyMergePatch(
      Map<String, Object> target, Map<String, Object> patch, int depth) {
    checkDepth(depth);
    var merged = new LinkedHashMap<String, Object>(copyJsonObject(target, depth));
    for (var entry : patch.entrySet()) {
      var key = requireStringKey(entry.getKey());
      var patchValue = entry.getValue();
      if (patchValue == null) {
        merged.remove(key);
      } else if (patchValue instanceof Map<?, ?> childPatch) {
        var existing = merged.get(key);
        var base =
            existing instanceof Map<?, ?> existingMap
                ? (Map<String, Object>) existingMap
                : Map.<String, Object>of();
        merged.put(key, applyMergePatch(base, (Map<String, Object>) childPatch, depth + 1));
      } else {
        merged.put(key, copyJsonValue(patchValue, depth + 1));
      }
    }
    return merged;
  }

  private static Map<String, Object> copyJsonObject(Map<?, ?> raw, int depth) {
    checkDepth(depth);
    var copy = new LinkedHashMap<String, Object>(raw.size());
    for (var entry : raw.entrySet()) {
      var key = requireStringKey(entry.getKey());
      copy.put(key, copyJsonValue(entry.getValue(), depth + 1));
    }
    return copy;
  }

  private static Object copyJsonValue(Object value, int depth) {
    checkDepth(depth);
    if (value == null || value instanceof String || value instanceof Boolean) {
      return value;
    }
    if (value instanceof Double d) {
      if (!Double.isFinite(d)) {
        throw new IllegalArgumentException("Widget JSON numbers must be finite.");
      }
      return d;
    }
    if (value instanceof Float f) {
      if (!Float.isFinite(f)) {
        throw new IllegalArgumentException("Widget JSON numbers must be finite.");
      }
      return f;
    }
    if (value instanceof Number) {
      return value;
    }
    if (value instanceof Map<?, ?> map) {
      return copyJsonObject(map, depth);
    }
    if (value instanceof List<?> list) {
      return list.stream().map(item -> copyJsonValue(item, depth + 1)).toList();
    }
    throw new IllegalArgumentException(
        "Widget state must contain only JSON objects, arrays, strings, numbers, booleans, or"
            + " null.");
  }

  private static String requireStringKey(Object rawKey) {
    if (!(rawKey instanceof String key)) {
      throw new IllegalArgumentException("Widget state keys must be strings.");
    }
    return key;
  }

  private static void checkDepth(int depth) {
    if (depth > MAX_JSON_DEPTH) {
      throw new IllegalArgumentException("Widget state exceeds maximum nesting depth.");
    }
  }
}
