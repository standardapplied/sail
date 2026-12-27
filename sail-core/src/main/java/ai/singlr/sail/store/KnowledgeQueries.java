/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/**
 * Visibility-enforced point reads, revision history, and delegated listing/search queries for
 * {@link KnowledgeStore}.
 */
final class KnowledgeQueries {

  private final Sqlite db;
  private final BlobStore blobs;
  private final KnowledgeFtsSearch search;

  KnowledgeQueries(Sqlite db, BlobStore blobs) {
    this.db = db;
    this.blobs = blobs;
    this.search = new KnowledgeFtsSearch(db, blobs, this);
  }

  KnowledgeTypes.ListPage list(
      KnowledgeTypes.AccessContext access, KnowledgeTypes.ListFilter filter) {
    return search.list(access, filter);
  }

  KnowledgeTypes.GrepResult grep(
      KnowledgeTypes.AccessContext access, KnowledgeTypes.GrepRequest req) {
    return search.grep(access, req);
  }

  Optional<KnowledgeTypes.KnowledgeFile> findByIdVisible(
      KnowledgeTypes.AccessContext access, String id, boolean includeDeleted) {
    if (Strings.isBlank(id)) {
      return Optional.empty();
    }
    var params = new ArrayList<Object>();
    var sql = new StringBuilder(KnowledgeSql.SELECT_COLS).append(" WHERE kf.id = ?");
    params.add(id.trim());
    if (!includeDeleted) {
      sql.append(" AND kf.deleted_at IS NULL");
    }
    sql.append(" AND ");
    KnowledgeSql.appendVisibilityClause(sql, params, access);
    var found = db.read(() -> db.queryOne(sql.toString(), KnowledgeSql::mapFile, params.toArray()));
    return found.filter(f -> KnowledgeSql.channelPermitted(access, f));
  }

  Optional<KnowledgeTypes.KnowledgeFile> findActiveByPathVisible(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String channelId,
      String path) {
    var normPath = KnowledgePath.validatePath(path);
    if (scope == KnowledgePath.Scope.PERSON && !access.allowPersonScope()) {
      return Optional.empty();
    }
    var cid =
        scope == KnowledgePath.Scope.CHANNEL
            ? Strings.requireNonBlank(channelId, "channel_id").trim()
            : "";
    var oid = scope == KnowledgePath.Scope.PERSON ? access.personId() : "";
    var params = new ArrayList<Object>();
    var sql =
        new StringBuilder(KnowledgeSql.SELECT_COLS)
            .append(
                " WHERE kf.scope = ? AND kf.channel_id = ? AND kf.owner_id = ?"
                    + " AND kf.path = ? AND kf.deleted_at IS NULL AND ");
    params.add(scope.wire());
    params.add(cid);
    params.add(oid);
    params.add(normPath);
    KnowledgeSql.appendVisibilityClause(sql, params, access);
    var found = db.read(() -> db.queryOne(sql.toString(), KnowledgeSql::mapFile, params.toArray()));
    return found.filter(f -> KnowledgeSql.channelPermitted(access, f));
  }

  List<KnowledgeTypes.Revision> revisions(String fileId) {
    return db.read(
        () ->
            db.query(
                """
                SELECT kr.file_id, kr.revision, kr.content_hash, kr.size_bytes, kr.line_count,
                       kr.author_id,
                       COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle, NULLIF(TRIM(r.name), ''), r.slug),
                       CASE WHEN f.id IS NOT NULL OR substr(kr.author_id, 1, 4) = 'fde_' THEN 'person' ELSE 'agent' END,
                       kr.summary, kr.created_at
                FROM knowledge_revisions kr
                LEFT JOIN fdes f ON f.id = kr.author_id
                LEFT JOIN routines r ON r.id = kr.author_id
                WHERE kr.file_id = ?1
                ORDER BY kr.revision DESC""",
                KnowledgeSql::mapRevision,
                fileId));
  }

  Optional<KnowledgeTypes.ReadResult> readById(
      KnowledgeTypes.AccessContext access,
      String id,
      int startLine,
      int lineCount,
      int maxChars,
      boolean includeDeleted) {
    return findByIdVisible(access, id, includeDeleted)
        .map(file -> sliceFile(file, startLine, lineCount, maxChars));
  }

  Optional<KnowledgeTypes.ReadResult> readByIdRaw(
      KnowledgeTypes.AccessContext access, String id, boolean includeDeleted) {
    return findByIdVisible(access, id, includeDeleted).map(this::rawFile);
  }

  Optional<KnowledgeTypes.ReadResult> readByPath(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String channelId,
      String path,
      int startLine,
      int lineCount,
      int maxChars) {
    return findActiveByPathVisible(access, scope, channelId, path)
        .map(file -> sliceFile(file, startLine, lineCount, maxChars));
  }

  Optional<KnowledgeTypes.ReadResult> readByPathRaw(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String channelId,
      String path) {
    return findActiveByPathVisible(access, scope, channelId, path).map(this::rawFile);
  }

  Optional<String> readRevisionContent(String fileId, int revision) {
    return findRevision(fileId, revision).map(rev -> blobs.text(rev.contentHash()));
  }

  Optional<KnowledgeTypes.Revision> findRevision(String fileId, int revision) {
    return db.read(
        () ->
            db.queryOne(
                """
                SELECT kr.file_id, kr.revision, kr.content_hash, kr.size_bytes, kr.line_count,
                       kr.author_id,
                       COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle, NULLIF(TRIM(r.name), ''), r.slug),
                       CASE WHEN f.id IS NOT NULL OR substr(kr.author_id, 1, 4) = 'fde_' THEN 'person' ELSE 'agent' END,
                       kr.summary, kr.created_at
                FROM knowledge_revisions kr
                LEFT JOIN fdes f ON f.id = kr.author_id
                LEFT JOIN routines r ON r.id = kr.author_id
                WHERE kr.file_id = ?1 AND kr.revision = ?2""",
                KnowledgeSql::mapRevision,
                fileId,
                revision));
  }

  private KnowledgeTypes.ReadResult rawFile(KnowledgeTypes.KnowledgeFile file) {
    var content = blobs.text(file.contentHash());
    var totalLines = file.lineCount();
    return new KnowledgeTypes.ReadResult(file, content, 1, totalLines, totalLines, false, true);
  }

  private KnowledgeTypes.ReadResult sliceFile(
      KnowledgeTypes.KnowledgeFile file, int startLine, int lineCount, int maxChars) {
    var slice =
        KnowledgeTextOps.sliceLines(blobs.text(file.contentHash()), startLine, lineCount, maxChars);
    return new KnowledgeTypes.ReadResult(
        file,
        slice.content(),
        slice.startLine(),
        slice.endLine(),
        slice.totalLines(),
        slice.truncated());
  }
}
