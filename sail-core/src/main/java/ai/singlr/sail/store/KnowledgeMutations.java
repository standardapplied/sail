/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.LineMerge;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.Objects;
import java.util.Optional;

/**
 * Transactional mutations for {@link KnowledgeStore}: CAS writes, atomic appends, metadata updates,
 * soft-delete trash, restore/revert, VACUUM-safe FTS5 synchronization, and {@code
 * knowledge.changed} stream events.
 */
final class KnowledgeMutations {

  private final Sqlite db;
  private final BlobStore blobs;
  private final StreamLog streamLog;
  private final InstantSource clock;
  private final KnowledgeQueries queries;

  KnowledgeMutations(
      Sqlite db,
      BlobStore blobs,
      StreamLog streamLog,
      InstantSource clock,
      KnowledgeQueries queries) {
    this.db = db;
    this.blobs = blobs;
    this.streamLog = streamLog;
    this.clock = clock;
    this.queries = queries;
  }

  private record ValidatedTarget(
      KnowledgePath.Scope scope, String channelId, String ownerId, String path, String summary) {}

  private static ValidatedTarget validateTarget(
      KnowledgePath.Scope rawScope,
      String rawChannelId,
      String rawOwnerId,
      String rawPath,
      String rawActorId,
      String rawSummary) {
    var path = KnowledgePath.validatePath(rawPath);
    var scope = Objects.requireNonNull(rawScope, "scope");
    var channelId = scope == KnowledgePath.Scope.CHANNEL ? requireChannelId(rawChannelId) : "";
    var ownerId = scope == KnowledgePath.Scope.PERSON ? requireOwnerId(rawOwnerId) : "";
    MessagingLimits.requirePersonId(rawActorId, "actor_id");
    return new ValidatedTarget(scope, channelId, ownerId, path, normalizeSummary(rawSummary));
  }

  KnowledgeTypes.WriteResult write(KnowledgeTypes.WriteRequest req) {
    Objects.requireNonNull(req, "req");
    var target =
        validateTarget(
            req.scope(), req.channelId(), req.ownerId(), req.path(), req.actorId(), req.summary());
    if (req.expectedRevision() < 0) {
      throw new IllegalArgumentException("expected_revision must be >= 0.");
    }
    var isSurgical = req.oldText() != null || req.newText() != null;
    if (isSurgical == (req.content() != null)) {
      throw new IllegalArgumentException(
          "Provide either content or (old_text, new_text), not both.");
    }
    try (var ignored = blobs.retain()) {
      return db.transaction(
          () ->
              writeInTx(
                  req,
                  target.scope(),
                  target.channelId(),
                  target.ownerId(),
                  target.path(),
                  target.summary(),
                  isSurgical));
    }
  }

  KnowledgeTypes.AppendOutcome append(KnowledgeTypes.AppendRequest req) {
    Objects.requireNonNull(req, "req");
    if (!Strings.isBlank(req.fileId())) {
      MessagingLimits.requirePersonId(req.actorId(), "actor_id");
      var summary = normalizeSummary(req.summary());
      try (var ignored = blobs.retain()) {
        return db.transaction(() -> appendInTx(req, null, "", "", null, summary));
      }
    }
    var target =
        validateTarget(
            req.scope(), req.channelId(), req.ownerId(), req.path(), req.actorId(), req.summary());
    try (var ignored = blobs.retain()) {
      return db.transaction(
          () ->
              appendInTx(
                  req,
                  target.scope(),
                  target.channelId(),
                  target.ownerId(),
                  target.path(),
                  target.summary()));
    }
  }

  KnowledgeTypes.WriteResult updateMeta(
      String id,
      String newPath,
      Boolean protectedFlag,
      Integer expectedRevision,
      String actorId,
      boolean mayModifyProtected) {
    MessagingLimits.requirePersonId(actorId, "actor_id");
    var validatedPath = newPath == null ? null : KnowledgePath.validatePath(newPath);
    return db.transaction(
        () -> {
          var now = clock.instant();
          var cur =
              findById(id)
                  .filter(f -> f.deletedAt() == null)
                  .orElseThrow(MessagingNotFoundException::knowledgeFile);
          var targetPath = validatedPath == null ? cur.path() : validatedPath;
          var touchesProtected =
              cur.effectiveProtected()
                  || KnowledgePath.isReservedProtected(targetPath)
                  || protectedFlag != null;
          KnowledgeSql.requireTxAccess(
              db,
              cur.scope(),
              cur.channelId(),
              cur.ownerId(),
              actorId,
              mayModifyProtected,
              touchesProtected,
              "modify");
          if (expectedRevision != null && cur.revision() != expectedRevision) {
            throw conflict(
                "Knowledge file '" + cur.path() + "' is at revision " + cur.revision() + ".", cur);
          }
          if (!targetPath.equals(cur.path())
              && findActive(cur.scope(), cur.channelId(), cur.ownerId(), targetPath).isPresent()) {
            throw new MessagingConflictException(
                "A knowledge file already exists at '" + targetPath + "'.");
          }
          var nextProtected = protectedFlag != null ? protectedFlag : cur.isProtected();
          var nextRev = cur.revision() + 1;
          db.execute(
              """
              UPDATE knowledge_files
              SET path = ?2, protected = ?3, revision = ?4, updated_by = ?5, updated_at = ?6
              WHERE id = ?1""",
              id,
              targetPath,
              nextProtected ? 1 : 0,
              nextRev,
              actorId,
              now);
          recordRevisionAndPrune(
              id,
              nextRev,
              cur.contentHash(),
              cur.sizeBytes(),
              cur.lineCount(),
              actorId,
              metaChangeSummary(cur.path(), targetPath, protectedFlag),
              now);
          if (!targetPath.equals(cur.path())) {
            syncFts(id, targetPath, blobs.text(cur.contentHash()));
          }
          var saved = loadById(id);
          return new KnowledgeTypes.WriteResult(
              saved, false, false, emitChanged(saved, false, now));
        });
  }

  KnowledgeTypes.WriteResult softDelete(
      String id, Integer expectedRevision, String actorId, boolean mayModifyProtected) {
    MessagingLimits.requirePersonId(actorId, "actor_id");
    return db.transaction(
        () -> {
          var now = clock.instant();
          var cur =
              findById(id)
                  .filter(f -> f.deletedAt() == null)
                  .orElseThrow(MessagingNotFoundException::knowledgeFile);
          KnowledgeSql.requireTxAccess(
              db,
              cur.scope(),
              cur.channelId(),
              cur.ownerId(),
              actorId,
              mayModifyProtected,
              cur.effectiveProtected(),
              "delete");
          if (expectedRevision != null && cur.revision() != expectedRevision) {
            throw conflict(
                "Knowledge file '"
                    + cur.path()
                    + "' is at revision "
                    + cur.revision()
                    + " (expected "
                    + expectedRevision
                    + ").",
                cur);
          }
          db.execute(
              "UPDATE knowledge_files SET deleted_at = ?2, updated_by = ?3, updated_at = ?2"
                  + " WHERE id = ?1",
              id,
              now,
              actorId);
          deleteFts(id);
          var saved = loadById(id);
          return new KnowledgeTypes.WriteResult(saved, false, false, emitChanged(saved, true, now));
        });
  }

  KnowledgeTypes.WriteResult restore(
      String id,
      Integer targetRevision,
      Integer expectedRevision,
      String actorId,
      boolean mayModifyProtected) {
    MessagingLimits.requirePersonId(actorId, "actor_id");
    try (var ignored = blobs.retain()) {
      return db.transaction(
          () -> restoreInTx(id, targetRevision, expectedRevision, actorId, mayModifyProtected));
    }
  }

  int purgeTrashedOlderThanDays(int retentionDays) {
    var cutoff = clock.instant().minus(java.time.Duration.ofDays(Math.max(1, retentionDays)));
    return db.transaction(
        () -> {
          db.execute(
              "DELETE FROM knowledge_files WHERE deleted_at IS NOT NULL AND deleted_at < ?1",
              cutoff);
          return db.changes();
        });
  }

  private KnowledgeTypes.WriteResult writeInTx(
      KnowledgeTypes.WriteRequest req,
      KnowledgePath.Scope scope,
      String channelId,
      String ownerId,
      String path,
      String summary,
      boolean isSurgical) {
    var now = clock.instant();
    var existingOpt = findActive(scope, channelId, ownerId, path);
    var touchesProtected =
        KnowledgePath.isReservedProtected(path)
            || existingOpt.map(KnowledgeTypes.KnowledgeFile::effectiveProtected).orElse(false)
            || req.protectedFlag() != null;
    KnowledgeSql.requireTxAccess(
        db,
        scope,
        channelId,
        ownerId,
        req.actorId(),
        req.mayModifyProtected(),
        touchesProtected,
        "modify");

    if (req.expectedRevision() == 0) {
      if (existingOpt.isPresent()) {
        var cur = existingOpt.get();
        throw conflict(
            "Knowledge file '" + path + "' already exists at revision " + cur.revision() + ".",
            cur);
      }
      if (isSurgical) {
        throw new IllegalArgumentException(
            "Surgical edit (old_text/new_text) requires an existing file revision.");
      }
      var bytes = KnowledgeTextOps.validateUtf8(req.content());
      var hash = blobs.putText(req.content());
      var id = "knw_" + Ids.newId();
      var explicitProtected = Boolean.TRUE.equals(req.protectedFlag());
      insertFileAndRevision(
          id,
          scope,
          channelId,
          ownerId,
          path,
          hash,
          bytes.length,
          KnowledgeTextOps.countLines(req.content()),
          explicitProtected,
          req.actorId(),
          summary,
          req.content(),
          now);
      var saved = loadById(id);
      return new KnowledgeTypes.WriteResult(saved, true, false, emitChanged(saved, false, now));
    }
    var cur = existingOpt.orElseThrow(MessagingNotFoundException::knowledgeFile);
    var merged = false;
    String nextContent;
    if (cur.revision() != req.expectedRevision()) {
      var mergedOpt = tryMerge(req, cur, isSurgical);
      if (mergedOpt.isEmpty()) {
        throw conflict(
            "Knowledge file '"
                + path
                + "' is at revision "
                + cur.revision()
                + " (expected "
                + req.expectedRevision()
                + ").",
            cur);
      }
      nextContent = mergedOpt.get();
      merged = true;
    } else {
      nextContent =
          isSurgical
              ? KnowledgeTextOps.applySurgicalEdit(
                  blobs.text(cur.contentHash()), req.oldText(), req.newText())
              : req.content();
    }
    var bytes = KnowledgeTextOps.validateUtf8(nextContent);
    var hash = blobs.putText(nextContent);
    var nextProtected = req.protectedFlag() != null ? req.protectedFlag() : cur.isProtected();
    updateContentAndRevision(
        cur.id(),
        path,
        hash,
        bytes.length,
        KnowledgeTextOps.countLines(nextContent),
        cur.revision() + 1,
        nextProtected,
        req.actorId(),
        summary,
        nextContent,
        now);
    var saved = loadById(cur.id());
    return new KnowledgeTypes.WriteResult(saved, false, merged, emitChanged(saved, false, now));
  }

  private Optional<String> tryMerge(
      KnowledgeTypes.WriteRequest req, KnowledgeTypes.KnowledgeFile cur, boolean isSurgical) {
    if (!req.merge() || isSurgical || req.expectedRevision() >= cur.revision()) {
      return Optional.empty();
    }
    KnowledgeTextOps.validateUtf8(req.content());
    var baseRev =
        queries
            .findRevision(cur.id(), req.expectedRevision())
            .filter(rev -> blobs.has(rev.contentHash()));
    if (baseRev.isEmpty()) {
      return Optional.empty();
    }
    return LineMerge.merge(
        blobs.text(baseRev.get().contentHash()), blobs.text(cur.contentHash()), req.content());
  }

  private KnowledgeTypes.AppendOutcome appendInTx(
      KnowledgeTypes.AppendRequest req,
      KnowledgePath.Scope scope,
      String channelId,
      String ownerId,
      String path,
      String summary) {
    var now = clock.instant();
    var byId = !Strings.isBlank(req.fileId());
    var existingOpt =
        byId
            ? findById(req.fileId().trim()).filter(f -> f.deletedAt() == null)
            : findActive(scope, channelId, ownerId, path);
    if (byId && existingOpt.isEmpty()) {
      throw MessagingNotFoundException.knowledgeFile();
    }
    var effectiveScope = byId ? existingOpt.get().scope() : scope;
    var effectiveChannelId = byId ? existingOpt.get().channelId() : channelId;
    var effectiveOwnerId = byId ? existingOpt.get().ownerId() : ownerId;
    var effectivePath = byId ? existingOpt.get().path() : path;
    var touchesProtected =
        KnowledgePath.isReservedProtected(effectivePath)
            || existingOpt.map(KnowledgeTypes.KnowledgeFile::effectiveProtected).orElse(false);
    KnowledgeSql.requireTxAccess(
        db,
        effectiveScope,
        effectiveChannelId,
        effectiveOwnerId,
        req.actorId(),
        req.mayModifyProtected(),
        touchesProtected,
        "append to");
    if (existingOpt.isEmpty() && !req.createIfMissing()) {
      throw MessagingNotFoundException.knowledgeFile();
    }

    var currentText = existingOpt.map(f -> blobs.text(f.contentHash())).orElse("");
    var appended =
        KnowledgeAppendOps.append(
            effectivePath, currentText, req.text(), req.rows(), req.idColumn());
    if (existingOpt.isPresent() && appended.appendedLines() == 0) {
      return new KnowledgeTypes.AppendOutcome(
          existingOpt.get(), false, 0, appended.skippedDuplicates(), streamLog.position());
    }
    var bytes = KnowledgeTextOps.validateUtf8(appended.content());
    var hash = blobs.putText(appended.content());
    var lineCount = KnowledgeTextOps.countLines(appended.content());
    if (existingOpt.isEmpty()) {
      var id = "knw_" + Ids.newId();
      insertFileAndRevision(
          id,
          scope,
          channelId,
          ownerId,
          effectivePath,
          hash,
          bytes.length,
          lineCount,
          false,
          req.actorId(),
          summary,
          appended.content(),
          now);
      var saved = loadById(id);
      return new KnowledgeTypes.AppendOutcome(
          saved,
          true,
          appended.appendedLines(),
          appended.skippedDuplicates(),
          emitChanged(saved, false, now));
    }
    var cur = existingOpt.get();
    updateContentAndRevision(
        cur.id(),
        effectivePath,
        hash,
        bytes.length,
        lineCount,
        cur.revision() + 1,
        cur.isProtected(),
        req.actorId(),
        summary,
        appended.content(),
        now);
    var saved = loadById(cur.id());
    return new KnowledgeTypes.AppendOutcome(
        saved,
        false,
        appended.appendedLines(),
        appended.skippedDuplicates(),
        emitChanged(saved, false, now));
  }

  private KnowledgeTypes.WriteResult restoreInTx(
      String id,
      Integer targetRevision,
      Integer expectedRevision,
      String actorId,
      boolean mayModifyProtected) {
    var now = clock.instant();
    var cur = findById(id).orElseThrow(MessagingNotFoundException::knowledgeFile);
    KnowledgeSql.requireTxAccess(
        db,
        cur.scope(),
        cur.channelId(),
        cur.ownerId(),
        actorId,
        mayModifyProtected,
        cur.effectiveProtected(),
        "restore");
    if (targetRevision != null && cur.deletedAt() != null) {
      throw new MessagingConflictException(
          "Restore the deleted file from trash before reverting to an older revision.");
    }
    if (expectedRevision != null && cur.revision() != expectedRevision) {
      throw conflict(
          "Knowledge file '" + cur.path() + "' is at revision " + cur.revision() + ".", cur);
    }
    if (targetRevision == null) {
      if (cur.deletedAt() == null) {
        return new KnowledgeTypes.WriteResult(cur, false, false, streamLog.position());
      }
      if (findActive(cur.scope(), cur.channelId(), cur.ownerId(), cur.path()).isPresent()) {
        throw new MessagingConflictException(
            "Cannot restore '" + cur.path() + "': an active file already exists at that path.");
      }
      db.execute(
          "UPDATE knowledge_files SET deleted_at = NULL, updated_by = ?2, updated_at = ?3"
              + " WHERE id = ?1",
          id,
          actorId,
          now);
      syncFts(id, cur.path(), blobs.text(cur.contentHash()));
      var saved = loadById(id);
      return new KnowledgeTypes.WriteResult(saved, false, false, emitChanged(saved, false, now));
    }
    var rev =
        queries
            .findRevision(id, targetRevision)
            .orElseThrow(MessagingNotFoundException::knowledgeRevision);
    var content = blobs.text(rev.contentHash());
    updateContentAndRevision(
        id,
        cur.path(),
        rev.contentHash(),
        rev.sizeBytes(),
        rev.lineCount(),
        cur.revision() + 1,
        cur.isProtected(),
        actorId,
        "Restored revision " + targetRevision,
        content,
        now);
    var saved = loadById(id);
    return new KnowledgeTypes.WriteResult(saved, false, false, emitChanged(saved, false, now));
  }

  private static String metaChangeSummary(String oldPath, String newPath, Boolean protectedFlag) {
    if (!oldPath.equals(newPath) && protectedFlag != null) {
      return normalizeSummary("Renamed from " + oldPath + " and set protected=" + protectedFlag);
    }
    if (!oldPath.equals(newPath)) {
      return normalizeSummary("Renamed from " + oldPath);
    }
    return "Set protected=" + protectedFlag;
  }

  private Optional<KnowledgeTypes.KnowledgeFile> findById(String id) {
    return db.queryOne(KnowledgeSql.SELECT_COLS + " WHERE kf.id = ?1", KnowledgeSql::mapFile, id);
  }

  private KnowledgeTypes.KnowledgeFile loadById(String id) {
    return findById(id).orElseThrow();
  }

  private Optional<KnowledgeTypes.KnowledgeFile> findActive(
      KnowledgePath.Scope scope, String channelId, String ownerId, String path) {
    return db.queryOne(
        KnowledgeSql.SELECT_COLS
            + " WHERE kf.scope = ?1 AND kf.channel_id = ?2 AND kf.owner_id = ?3"
            + " AND kf.path = ?4 AND kf.deleted_at IS NULL",
        KnowledgeSql::mapFile,
        scope.wire(),
        channelId,
        ownerId,
        path);
  }

  private void insertFileAndRevision(
      String id,
      KnowledgePath.Scope scope,
      String channelId,
      String ownerId,
      String path,
      String hash,
      long sizeBytes,
      int lineCount,
      boolean isProtected,
      String actorId,
      String summary,
      String content,
      Instant now) {
    db.execute(
        """
        INSERT INTO knowledge_files (
            id, scope, channel_id, owner_id, path, content_hash, size_bytes,
            line_count, revision, protected, created_by, created_at, updated_by, updated_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 1, ?9, ?10, ?11, ?10, ?11)""",
        id,
        scope.wire(),
        channelId,
        ownerId,
        path,
        hash,
        sizeBytes,
        lineCount,
        isProtected ? 1 : 0,
        actorId,
        now);
    recordRevisionAndPrune(id, 1, hash, sizeBytes, lineCount, actorId, summary, now);
    syncFts(id, path, content);
  }

  private void updateContentAndRevision(
      String id,
      String path,
      String hash,
      long sizeBytes,
      int lineCount,
      int nextRev,
      boolean isProtected,
      String actorId,
      String summary,
      String content,
      Instant now) {
    db.execute(
        """
        UPDATE knowledge_files
        SET content_hash = ?2, size_bytes = ?3, line_count = ?4, revision = ?5,
            protected = ?6, updated_by = ?7, updated_at = ?8
        WHERE id = ?1""",
        id,
        hash,
        sizeBytes,
        lineCount,
        nextRev,
        isProtected ? 1 : 0,
        actorId,
        now);
    recordRevisionAndPrune(id, nextRev, hash, sizeBytes, lineCount, actorId, summary, now);
    syncFts(id, path, content);
  }

  private void recordRevisionAndPrune(
      String fileId,
      int revision,
      String hash,
      long sizeBytes,
      int lineCount,
      String authorId,
      String summary,
      Instant at) {
    db.execute(
        """
        INSERT INTO knowledge_revisions (
            file_id, revision, content_hash, size_bytes, line_count, author_id, summary, created_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)""",
        fileId,
        revision,
        hash,
        sizeBytes,
        lineCount,
        authorId,
        summary,
        at);
    var minKeep = revision - KnowledgeStore.MAX_REVISIONS_PER_FILE + 1;
    if (minKeep > 1) {
      db.execute(
          "DELETE FROM knowledge_revisions WHERE file_id = ?1 AND revision < ?2", fileId, minKeep);
    }
  }

  private void syncFts(String fileId, String path, String content) {
    var existingRowId =
        db.queryOne(
            "SELECT fts_rowid FROM knowledge_fts_map WHERE file_id = ?1",
            r -> r.integer(0),
            fileId);
    long ftsRowId;
    if (existingRowId.isPresent()) {
      ftsRowId = existingRowId.get();
      db.execute("DELETE FROM knowledge_fts WHERE rowid = ?1", ftsRowId);
    } else {
      db.execute("INSERT INTO knowledge_fts_map (file_id) VALUES (?1)", fileId);
      ftsRowId =
          db.queryOne(
                  "SELECT fts_rowid FROM knowledge_fts_map WHERE file_id = ?1",
                  r -> r.integer(0),
                  fileId)
              .orElseThrow();
    }
    db.execute(
        "INSERT INTO knowledge_fts (rowid, path, body) VALUES (?1, ?2, ?3)",
        ftsRowId,
        path,
        content);
  }

  private void deleteFts(String fileId) {
    db.queryOne(
            "SELECT fts_rowid FROM knowledge_fts_map WHERE file_id = ?1", r -> r.integer(0), fileId)
        .ifPresent(
            ftsRowId -> {
              db.execute("DELETE FROM knowledge_fts WHERE rowid = ?1", ftsRowId);
              db.execute("DELETE FROM knowledge_fts_map WHERE fts_rowid = ?1", ftsRowId);
            });
  }

  private long emitChanged(KnowledgeTypes.KnowledgeFile file, boolean deleted, Instant at) {
    var audience =
        switch (file.scope()) {
          case COMPANY -> StreamLog.Audience.company();
          case CHANNEL -> StreamLog.Audience.channel(file.channelId());
          case PERSON -> StreamLog.Audience.personOnly(file.ownerId());
        };
    var obj = new LinkedHashMap<String, Object>();
    obj.put("id", file.id());
    obj.put("scope", file.scope().wire());
    if (file.scope() == KnowledgePath.Scope.CHANNEL) {
      obj.put("channel_id", file.channelId());
    }
    obj.put("path", file.path());
    obj.put("revision", file.revision());
    obj.put("deleted", deleted);
    return streamLog.append(audience, StreamLog.EventType.KNOWLEDGE_CHANGED, obj, at);
  }

  private static KnowledgeTypes.RevisionConflictException conflict(
      String message, KnowledgeTypes.KnowledgeFile current) {
    return new KnowledgeTypes.RevisionConflictException(
        message,
        current.revision(),
        current.updatedBy(),
        current.updatedByName(),
        current.updatedAt());
  }

  private static String requireChannelId(String channelId) {
    if (Strings.isBlank(channelId)) {
      throw new IllegalArgumentException("channel_id is required for channel scope.");
    }
    return channelId.trim();
  }

  private static String requireOwnerId(String ownerId) {
    MessagingLimits.requirePersonId(ownerId, "owner_id");
    return ownerId;
  }

  private static String normalizeSummary(String summary) {
    if (Strings.isBlank(summary)) {
      return "";
    }
    var trimmed = summary.trim();
    if (trimmed.length() <= KnowledgeStore.MAX_SUMMARY_CHARS) {
      return trimmed;
    }
    var cut = KnowledgeStore.MAX_SUMMARY_CHARS;
    if (Character.isHighSurrogate(trimmed.charAt(cut - 1))) {
      cut--;
    }
    return trimmed.substring(0, cut);
  }
}
