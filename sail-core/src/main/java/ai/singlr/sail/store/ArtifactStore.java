/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.io.InputStream;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Durable, visibility-enforced Artifacts Library backed by content-addressed {@link BlobStore}
 * storage, FTS5 search ({@code artifacts_fts}), atomic {@code artifact_published} thread notes, and
 * live {@link StreamLog.EventType#ARTIFACT_PUBLISHED} / {@link
 * StreamLog.EventType#ARTIFACT_DELETED} events. Holds a {@link BlobStore.Scope} across blob ingest
 * and row insert so concurrent blob GC can never collect an in-flight artifact.
 */
public final class ArtifactStore {

  public static final long MAX_ARTIFACT_BYTES = 50L * 1024 * 1024;
  public static final long MAX_WIDGET_BYTES = 2L * 1024 * 1024;
  public static final int DEFAULT_LIMIT = 50;
  public static final int MAX_LIMIT = 100;
  private static final int MAX_TITLE_CHARS = 240;

  public record Artifact(
      String id,
      String title,
      ArtifactKinds.Kind kind,
      String mimeType,
      String filename,
      String contentHash,
      long sizeBytes,
      ArtifactKinds.Scope scope,
      String channelId,
      String threadId,
      String ownerId,
      String createdBy,
      String workspacePath,
      String sourceUrl,
      Map<String, Object> meta,
      Instant createdAt,
      Instant updatedAt) {

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("id", id);
      map.put("title", title);
      map.put("kind", kind.wire());
      map.put("mime_type", mimeType);
      map.put("filename", filename);
      map.put("content_hash", contentHash);
      map.put("size_bytes", sizeBytes);
      map.put("scope", scope.wire());
      if (channelId != null && scope != ArtifactKinds.Scope.COMPANY) {
        map.put("channel_id", channelId);
      }
      if (threadId != null
          && (scope == ArtifactKinds.Scope.THREAD || scope == ArtifactKinds.Scope.PERSON)) {
        map.put("thread_id", threadId);
      }
      map.put("owner_id", ownerId);
      map.put("created_by", createdBy);
      if (workspacePath != null) {
        map.put("workspace_path", workspacePath);
      }
      if (sourceUrl != null) {
        map.put("source_url", sourceUrl);
      }
      if (meta != null && !meta.isEmpty()) {
        map.put("meta", meta);
      }
      map.put("content_url", "/v1/artifacts/" + id + "/content");
      map.put("created_at", DateTimeUtils.format(createdAt));
      map.put("updated_at", DateTimeUtils.format(updatedAt));
      return map;
    }
  }

  public record PublishRequest(
      String title,
      ArtifactKinds.Kind kind,
      String mimeType,
      String filename,
      ArtifactKinds.Scope scope,
      String channelId,
      String threadId,
      String ownerId,
      String createdBy,
      String workspacePath,
      String sourceUrl,
      Map<String, Object> meta) {}

  public record Filter(
      ArtifactKinds.Kind kind,
      ArtifactKinds.Scope scope,
      String channelId,
      String threadId,
      String ownerId,
      String query,
      int limit,
      String cursor) {}

  public record Page(List<Artifact> artifacts, Optional<String> nextCursor) {
    public Page {
      artifacts = List.copyOf(artifacts);
    }
  }

  public static final class TooLargeException extends IllegalArgumentException {
    private final long maxBytes;

    public TooLargeException(long maxBytes) {
      super("Artifact exceeds the " + (maxBytes / (1024 * 1024)) + " MiB limit.");
      this.maxBytes = maxBytes;
    }

    public long maxBytes() {
      return maxBytes;
    }
  }

  static final String SELECT_VISIBLE_COLS =
      "SELECT a.id, a.title, a.kind, a.mime_type, a.filename, a.content_hash, a.size_bytes,"
          + " a.scope, "
          + ArtifactVisibility.visibleChannelIdExpr("?1")
          + ", "
          + ArtifactVisibility.visibleThreadIdExpr("?1")
          + ", a.owner_id, a.created_by, a.workspace_path,"
          + " a.source_url, a.meta_json, a.created_at, a.updated_at FROM artifacts a ";

  static final String VISIBILITY_CLAUSE = " " + ArtifactVisibility.clause("?1") + " ";

  private final Sqlite db;
  private final BlobStore blobs;
  private final StreamLog streamLog;
  private final InstantSource clock;

  public ArtifactStore(Sqlite db, BlobStore blobs, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.blobs = Objects.requireNonNull(blobs, "blobs");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  public BlobStore blobs() {
    return blobs;
  }

  /** Returns a {@link WidgetStateStore} bound to this store's database, stream log, and clock. */
  public WidgetStateStore widgets() {
    return new WidgetStateStore(db, this, streamLog, clock);
  }

  /**
   * Streams {@code content} (bounded to {@value #MAX_ARTIFACT_BYTES}) into {@link BlobStore} under
   * a retention scope, inserts the {@code artifacts} row, and emits {@code artifact.published}
   * atomically in the same write transaction.
   */
  public Positioned<Artifact> publish(PublishRequest req, InputStream content) {
    return publish(req, content, null);
  }

  /**
   * Streams {@code content} (bounded to {@value #MAX_ARTIFACT_BYTES}, or {@value #MAX_WIDGET_BYTES}
   * for widgets) into {@link BlobStore} under a retention scope, inserts the {@code artifacts} row,
   * optionally initializes widget state, and emits events atomically in the same write transaction.
   */
  public Positioned<Artifact> publish(
      PublishRequest req, InputStream content, Map<String, Object> initialState) {
    Objects.requireNonNull(req, "req");
    Objects.requireNonNull(content, "content");
    MessagingLimits.requirePersonId(req.ownerId(), "Owner id");
    var createdBy = Strings.isBlank(req.createdBy()) ? req.ownerId() : req.createdBy().strip();
    var filename = ArtifactKinds.sanitizeFilename(req.filename());
    var rawMime = ArtifactKinds.sanitizeMimeType(req.mimeType(), filename);
    var kind = req.kind() != null ? req.kind() : ArtifactKinds.inferKind(filename, rawMime);
    if (initialState != null && kind != ArtifactKinds.Kind.WIDGET) {
      throw new IllegalArgumentException("initial_state is only supported for widget artifacts.");
    }
    WidgetStateStore.validateState(initialState);
    var mimeType =
        kind == ArtifactKinds.Kind.WIDGET
            ? ArtifactKinds.normalizeWidgetMimeType(rawMime)
            : rawMime;
    var maxBytes = kind == ArtifactKinds.Kind.WIDGET ? MAX_WIDGET_BYTES : MAX_ARTIFACT_BYTES;
    var title = normalizeTitle(req.title(), filename);
    var scope = Objects.requireNonNull(req.scope(), "scope");
    var metaJson =
        req.meta() == null || req.meta().isEmpty() ? "{}" : YamlUtil.dumpJson(req.meta());
    var workspacePath = Strings.isBlank(req.workspacePath()) ? null : req.workspacePath().strip();
    var sourceUrl = ArtifactKinds.sanitizeSourceUrl(req.sourceUrl());

    try (var retention = blobs.retain()) {
      var bounded = new BoundedInputStream(content, maxBytes);
      var hash = blobs.put(bounded);
      var size = bounded.bytesRead();
      return db.transaction(
          () -> {
            var resolved =
                ArtifactEvents.resolveScopeAndAudience(
                    db, scope, req.channelId(), req.threadId(), req.ownerId());
            var now = clock.instant();
            var nowMs = now.toEpochMilli();
            var id = Ids.newId().toString();
            db.execute(
                """
                INSERT INTO artifacts (
                    id, title, kind, mime_type, filename, content_hash, size_bytes,
                    scope, channel_id, thread_id, owner_id, created_by,
                    workspace_path, source_url, meta_json, created_at, updated_at)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17)
                """,
                id,
                title,
                kind.wire(),
                mimeType,
                filename,
                hash,
                size,
                scope.wire(),
                resolved.channelId(),
                resolved.threadId(),
                req.ownerId(),
                createdBy,
                workspacePath,
                sourceUrl,
                metaJson,
                nowMs,
                nowMs);
            var projected =
                db.queryOne(
                        SELECT_VISIBLE_COLS + "WHERE a.id = ?2",
                        ArtifactStore::mapRow,
                        req.ownerId(),
                        id)
                    .orElseThrow();
            var seq = ArtifactEvents.emitPublished(db, streamLog, projected, resolved, now);
            if (kind == ArtifactKinds.Kind.WIDGET && initialState != null) {
              seq =
                  widgets()
                      .initializeOrResetInTx(projected, req.ownerId(), initialState, false)
                      .seq();
            }
            return new Positioned<>(projected, seq);
          });
    }
  }

  public Positioned<Optional<Artifact>> findVisible(String personId, String artifactId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    if (Strings.isBlank(artifactId)) {
      return new Positioned<>(Optional.empty(), streamLog.position());
    }
    return db.read(
        () -> {
          var found =
              db.queryOne(
                  SELECT_VISIBLE_COLS + "WHERE a.id = ?2 AND" + VISIBILITY_CLAUSE,
                  ArtifactStore::mapRow,
                  personId,
                  artifactId.strip());
          return new Positioned<>(found, streamLog.position());
        });
  }

  public Positioned<Artifact> requireVisible(String personId, String artifactId) {
    var result = findVisible(personId, artifactId);
    var artifact = result.value().orElseThrow(() -> MessagingNotFoundException.artifact());
    return new Positioned<>(artifact, result.seq());
  }

  public Positioned<Page> list(String personId, Filter filter) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var limit = filter.limit() <= 0 ? DEFAULT_LIMIT : Math.min(filter.limit(), MAX_LIMIT);
    return db.read(
        () -> {
          var sql = new StringBuilder(SELECT_VISIBLE_COLS);
          var params = new ArrayList<Object>();
          params.add(personId); // ?1

          String ftsQuery = null;
          String likePattern = null;
          if (!Strings.isBlank(filter.query())) {
            var trimmedQuery = filter.query().strip();
            ftsQuery = SearchQuery.toFtsQuery(trimmedQuery);
            if (ftsQuery != null && !ftsQuery.isEmpty()) {
              sql.append(
                  "JOIN artifacts_fts_map fm ON fm.artifact_id = a.id"
                      + " JOIN artifacts_fts ON artifacts_fts.rowid = fm.fts_rowid ");
            } else {
              likePattern =
                  "%"
                      + trimmedQuery
                          .toLowerCase(java.util.Locale.ROOT)
                          .replace("\\", "\\\\")
                          .replace("%", "\\%")
                          .replace("_", "\\_")
                      + "%";
            }
          }
          sql.append("WHERE").append(VISIBILITY_CLAUSE);
          if (ftsQuery != null && !ftsQuery.isEmpty()) {
            params.add(ftsQuery);
            sql.append(" AND artifacts_fts MATCH ?").append(params.size());
          } else if (likePattern != null) {
            params.add(likePattern);
            var idx = params.size();
            sql.append(" AND (LOWER(a.title) LIKE ?")
                .append(idx)
                .append(" ESCAPE '\\' OR LOWER(a.filename) LIKE ?")
                .append(idx)
                .append(" ESCAPE '\\')");
          }
          if (filter.kind() != null) {
            params.add(filter.kind().wire());
            sql.append(" AND a.kind = ?").append(params.size());
          }
          if (filter.scope() != null) {
            params.add(filter.scope().wire());
            sql.append(" AND a.scope = ?").append(params.size());
          }
          if (!Strings.isBlank(filter.channelId())) {
            params.add(filter.channelId().strip());
            sql.append(" AND a.scope != 'company' AND a.channel_id = ?")
                .append(params.size())
                .append(" AND ")
                .append(ArtifactVisibility.channelMemberExists("?1"));
          }
          if (!Strings.isBlank(filter.threadId())) {
            params.add(filter.threadId().strip());
            sql.append(" AND a.thread_id = ?")
                .append(params.size())
                .append(" AND ")
                .append(ArtifactVisibility.threadVisibleExists("?1"));
          }
          if (!Strings.isBlank(filter.ownerId())) {
            params.add(filter.ownerId().strip());
            sql.append(" AND a.owner_id = ?").append(params.size());
          }
          if (!Strings.isBlank(filter.cursor())) {
            var cur = parseCursor(filter.cursor());
            params.add(cur.updatedAtMs());
            var tsIdx = params.size();
            params.add(cur.id());
            var idIdx = params.size();
            sql.append(" AND (a.updated_at < ?")
                .append(tsIdx)
                .append(" OR (a.updated_at = ?")
                .append(tsIdx)
                .append(" AND a.id < ?")
                .append(idIdx)
                .append("))");
          }
          params.add(limit + 1);
          sql.append(" ORDER BY a.updated_at DESC, a.id DESC LIMIT ?").append(params.size());

          var rows = db.query(sql.toString(), ArtifactStore::mapRow, params.toArray());
          Optional<String> next = Optional.empty();
          if (rows.size() > limit) {
            rows = rows.subList(0, limit);
            var last = rows.getLast();
            next = Optional.of(last.updatedAt().toEpochMilli() + ":" + last.id());
          }
          return new Positioned<>(new Page(rows, next), streamLog.position());
        });
  }

  public Positioned<Artifact> updateSourceUrl(
      String personId, String artifactId, String sourceUrl, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var safeUrl = ArtifactKinds.sanitizeSourceUrl(sourceUrl);
    return db.transaction(
        () -> {
          var existing =
              db.queryOne(
                      SELECT_VISIBLE_COLS + "WHERE a.id = ?2 AND" + VISIBILITY_CLAUSE,
                      ArtifactStore::mapRow,
                      personId,
                      artifactId)
                  .orElseThrow(() -> MessagingNotFoundException.artifact());
          requireCanModify(personId, existing, isAdmin);
          var now = clock.instant();
          db.execute(
              "UPDATE artifacts SET source_url = ?1, updated_at = ?2 WHERE id = ?3",
              safeUrl,
              now.toEpochMilli(),
              artifactId);
          var updated =
              db.queryOne(
                      SELECT_VISIBLE_COLS + "WHERE a.id = ?2",
                      ArtifactStore::mapRow,
                      personId,
                      artifactId)
                  .orElseThrow();
          return new Positioned<>(updated, streamLog.position());
        });
  }

  /**
   * Replaces the HTML bundle of an existing {@link ArtifactKinds.Kind#WIDGET} artifact in place,
   * preserving its {@code widget_states} row while emitting an updated {@code artifact.published}
   * event to its visibility audience.
   */
  public Positioned<Artifact> updateWidgetContent(
      String personId,
      String artifactId,
      String rawTitle,
      String rawFilename,
      String rawMimeType,
      String rawWorkspacePath,
      InputStream content,
      boolean isAdmin) {
    return updateWidgetContent(
        personId,
        artifactId,
        rawTitle,
        rawFilename,
        rawMimeType,
        rawWorkspacePath,
        content,
        isAdmin,
        null,
        false);
  }

  /**
   * Replaces the HTML bundle of an existing {@link ArtifactKinds.Kind#WIDGET} artifact in place,
   * optionally initializing or resetting its {@code widget_states} row atomically in the same write
   * transaction. Pre-checks visibility, widget kind, and modify authorization before ingesting
   * bytes into {@link BlobStore}.
   */
  public Positioned<Artifact> updateWidgetContent(
      String personId,
      String artifactId,
      String rawTitle,
      String rawFilename,
      String rawMimeType,
      String rawWorkspacePath,
      InputStream content,
      boolean isAdmin,
      Map<String, Object> initialState,
      boolean resetState) {
    MessagingLimits.requirePersonId(personId, "Person id");
    if (Strings.isBlank(artifactId)) {
      throw MessagingNotFoundException.artifact();
    }
    Objects.requireNonNull(content, "content");
    WidgetStateStore.validateState(initialState);
    var filename = ArtifactKinds.sanitizeFilename(rawFilename);
    var mimeType =
        ArtifactKinds.normalizeWidgetMimeType(
            ArtifactKinds.sanitizeMimeType(rawMimeType, filename));
    var workspacePath = Strings.isBlank(rawWorkspacePath) ? null : rawWorkspacePath.strip();
    var id = artifactId.strip();

    db.read(() -> requireModifiableWidget(personId, id, isAdmin));

    try (var retention = blobs.retain()) {
      var bounded = new BoundedInputStream(content, MAX_WIDGET_BYTES);
      var hash = blobs.put(bounded);
      var size = bounded.bytesRead();
      return db.transaction(
          () -> {
            var existing = requireModifiableWidget(personId, id, isAdmin);
            var title =
                Strings.isBlank(rawTitle) ? existing.title() : normalizeTitle(rawTitle, filename);
            var effectiveWorkspacePath =
                workspacePath != null ? workspacePath : existing.workspacePath();
            var now = clock.instant();
            db.execute(
                """
                UPDATE artifacts
                   SET title = ?1,
                       mime_type = ?2,
                       filename = ?3,
                       content_hash = ?4,
                       size_bytes = ?5,
                       workspace_path = ?6,
                       updated_at = ?7
                 WHERE id = ?8
                """,
                title,
                mimeType,
                filename,
                hash,
                size,
                effectiveWorkspacePath,
                now.toEpochMilli(),
                id);
            var updated =
                db.queryOne(
                        SELECT_VISIBLE_COLS + "WHERE a.id = ?2",
                        ArtifactStore::mapRow,
                        personId,
                        id)
                    .orElseThrow();
            var seq = ArtifactEvents.emitUpdated(db, streamLog, updated, now);
            if (resetState || initialState != null) {
              seq =
                  widgets()
                      .initializeOrResetInTx(updated, personId, initialState, resetState)
                      .seq();
            }
            return new Positioned<>(updated, seq);
          });
    }
  }

  private Artifact requireModifiableWidget(String personId, String id, boolean isAdmin) {
    var existing =
        db.queryOne(
                SELECT_VISIBLE_COLS + "WHERE a.id = ?2 AND" + VISIBILITY_CLAUSE,
                ArtifactStore::mapRow,
                personId,
                id)
            .orElseThrow(MessagingNotFoundException::artifact);
    if (existing.kind() != ArtifactKinds.Kind.WIDGET) {
      throw new IllegalArgumentException(
          "Only widget artifacts can be updated in place via artifact_id.");
    }
    requireCanModify(personId, existing, isAdmin);
    return existing;
  }

  public Positioned<Boolean> delete(String personId, String artifactId, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.transaction(
        () -> {
          var existing =
              db.queryOne(
                      SELECT_VISIBLE_COLS + "WHERE a.id = ?2 AND" + VISIBILITY_CLAUSE,
                      ArtifactStore::mapRow,
                      personId,
                      artifactId)
                  .orElseThrow(() -> MessagingNotFoundException.artifact());
          requireCanModify(personId, existing, isAdmin);
          db.execute("DELETE FROM artifacts WHERE id = ?1", artifactId);
          var seq = ArtifactEvents.emitDeleted(db, streamLog, existing, clock.instant());
          return new Positioned<>(true, seq);
        });
  }

  private static void requireCanModify(String personId, Artifact artifact, boolean isAdmin) {
    if (artifact.ownerId().equals(personId)) {
      return;
    }
    if (isAdmin && artifact.scope() != ArtifactKinds.Scope.PERSON) {
      return;
    }
    throw new MessagingRefusedException("Only the artifact owner or an admin may modify it.");
  }

  private static String normalizeTitle(String rawTitle, String fallbackFilename) {
    var text = Strings.isBlank(rawTitle) ? fallbackFilename : rawTitle.strip();
    if (text.length() > MAX_TITLE_CHARS) {
      throw new IllegalArgumentException("Artifact title exceeds 240 characters.");
    }
    return text;
  }

  private record Cursor(long updatedAtMs, String id) {}

  private static Cursor parseCursor(String raw) {
    var colon = raw.indexOf(':');
    if (colon <= 0 || colon == raw.length() - 1) {
      throw new IllegalArgumentException("Invalid artifact cursor.");
    }
    try {
      return new Cursor(Long.parseLong(raw.substring(0, colon)), raw.substring(colon + 1));
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException("Invalid artifact cursor.", e);
    }
  }

  private static Artifact mapRow(Sqlite.Row row) {
    var metaRaw = row.text(14);
    var meta = Strings.isBlank(metaRaw) ? Map.<String, Object>of() : YamlUtil.parseMap(metaRaw);
    return new Artifact(
        row.text(0),
        row.text(1),
        ArtifactKinds.Kind.parse(row.text(2)),
        row.text(3),
        row.text(4),
        row.text(5),
        row.integer(6),
        ArtifactKinds.Scope.parse(row.text(7)),
        row.text(8),
        row.text(9),
        row.text(10),
        row.text(11),
        row.text(12),
        row.text(13),
        meta,
        Instant.ofEpochMilli(row.integer(15)),
        Instant.ofEpochMilli(row.integer(16)));
  }

  private static final class BoundedInputStream extends InputStream {
    private final InputStream delegate;
    private final long maxBytes;
    private long count;

    BoundedInputStream(InputStream delegate, long maxBytes) {
      this.delegate = delegate;
      this.maxBytes = maxBytes;
    }

    long bytesRead() {
      return count;
    }

    @Override
    public int read() throws IOException {
      var b = delegate.read();
      if (b >= 0) {
        count++;
        if (count > maxBytes) {
          throw new TooLargeException(maxBytes);
        }
      }
      return b;
    }

    @Override
    public int read(byte[] b, int off, int len) throws IOException {
      var n = delegate.read(b, off, len);
      if (n > 0) {
        count += n;
        if (count > maxBytes) {
          throw new TooLargeException(maxBytes);
        }
      }
      return n;
    }
  }
}
