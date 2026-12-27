/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.regex.Pattern;

/**
 * VACUUM-safe FTS5 full-text search and bounded ReDoS-safe grep over visible {@link KnowledgeStore}
 * files.
 */
final class KnowledgeFtsSearch {

  private static final int MAX_FTS_CANDIDATES = 1_000;
  private static final int MAX_GREP_FILES = 250;
  private static final long MAX_GREP_BYTES = 16L * 1024 * 1024;

  private final Sqlite db;
  private final BlobStore blobs;
  private final KnowledgeListing listing;

  KnowledgeFtsSearch(Sqlite db, BlobStore blobs, KnowledgeQueries queries) {
    this.db = db;
    this.blobs = blobs;
    this.listing = new KnowledgeListing(db, queries);
  }

  KnowledgeTypes.ListPage list(
      KnowledgeTypes.AccessContext access, KnowledgeTypes.ListFilter filter) {
    var limit =
        Math.clamp(
            filter.limit() <= 0 ? KnowledgeListing.DEFAULT_LIMIT : filter.limit(),
            1,
            KnowledgeListing.MAX_LIMIT);
    var prefix = KnowledgePath.validatePrefix(filter.prefix());
    var glob = KnowledgePath.validateGlob(filter.glob());
    if (filter.scope() == KnowledgePath.Scope.PERSON && !access.allowPersonScope()) {
      return new KnowledgeTypes.ListPage(List.of(), Optional.empty());
    }
    var hasQuery = !Strings.isBlank(filter.query());
    if (hasQuery && filter.includeDeleted()) {
      throw new IllegalArgumentException(
          "Cannot combine include_deleted=true with search query q.");
    }
    if (hasQuery) {
      return listFts(access, filter, prefix, glob, limit);
    }
    return listing.listPlain(access, filter, prefix, glob, limit);
  }

  KnowledgeTypes.GrepResult grep(
      KnowledgeTypes.AccessContext access, KnowledgeTypes.GrepRequest req) {
    var compiled = KnowledgeGrepOps.compilePattern(req.pattern(), req.regex());
    var glob = KnowledgeGlob.validate(req.glob());
    var limit =
        Math.clamp(
            req.limit() <= 0 ? KnowledgeGrepOps.DEFAULT_GREP_LIMIT : req.limit(),
            1,
            KnowledgeGrepOps.MAX_GREP_LIMIT);
    var context = Math.clamp(req.contextLines(), 0, KnowledgeGrepOps.MAX_GREP_CONTEXT);
    if (req.scope() == KnowledgePath.Scope.PERSON && !access.allowPersonScope()) {
      return new KnowledgeTypes.GrepResult(List.of(), false);
    }
    return scanFilesForGrep(access, req, compiled, glob, context, limit);
  }

  private KnowledgeTypes.ListPage listFts(
      KnowledgeTypes.AccessContext access,
      KnowledgeTypes.ListFilter filter,
      String prefix,
      String glob,
      int limit) {
    var ftsQuery = SearchQuery.toFtsQuery(filter.query().trim());
    if (Strings.isBlank(ftsQuery)) {
      return new KnowledgeTypes.ListPage(List.of(), Optional.empty());
    }
    var candidates = queryFts(access, filter, prefix, ftsQuery);
    var filtered = new ArrayList<KnowledgeTypes.KnowledgeFile>();
    var afterCursor = Strings.isBlank(filter.cursor()) ? null : filter.cursor().trim();
    var passedCursor = afterCursor == null;
    for (var file : candidates) {
      if (!glob.isEmpty() && !KnowledgePath.matchesGlob(file.path(), glob)) {
        continue;
      }
      if (!passedCursor) {
        if (file.id().equals(afterCursor)) {
          passedCursor = true;
        }
        continue;
      }
      filtered.add(file);
      if (filtered.size() > limit) {
        break;
      }
    }
    return KnowledgeSql.toPage(filtered, limit);
  }

  private List<KnowledgeTypes.KnowledgeFile> queryFts(
      KnowledgeTypes.AccessContext access,
      KnowledgeTypes.ListFilter filter,
      String prefix,
      String ftsQuery) {
    var sql =
        new StringBuilder(
            """
            SELECT kf.id, kf.scope, kf.channel_id, kf.owner_id, kf.path, kf.content_hash,
                   kf.size_bytes, kf.line_count, kf.revision, kf.protected,
                   kf.created_by,
                   COALESCE(NULLIF(TRIM(fc.display_name), ''), fc.handle, NULLIF(TRIM(rc.name), ''), rc.slug),
                   kf.created_at,
                   kf.updated_by,
                   COALESCE(NULLIF(TRIM(fu.display_name), ''), fu.handle, NULLIF(TRIM(ru.name), ''), ru.slug),
                   kf.updated_at, kf.deleted_at
            FROM knowledge_fts f
            JOIN knowledge_fts_map fm ON fm.fts_rowid = f.rowid
            JOIN knowledge_files kf ON kf.id = fm.file_id
            LEFT JOIN fdes fc ON fc.id = kf.created_by
            LEFT JOIN routines rc ON rc.id = kf.created_by
            LEFT JOIN fdes fu ON fu.id = kf.updated_by
            LEFT JOIN routines ru ON ru.id = kf.updated_by
            WHERE knowledge_fts MATCH ?
              AND kf.deleted_at IS NULL
              AND """);
    var params = new ArrayList<Object>();
    params.add(ftsQuery);
    KnowledgeSql.appendVisibilityClause(sql, params, access);
    if (filter.scope() != null) {
      sql.append(" AND kf.scope = ?");
      params.add(filter.scope().wire());
      if (filter.scope() == KnowledgePath.Scope.PERSON) {
        sql.append(" AND kf.owner_id = ?");
        params.add(access.personId());
      }
    }
    if (!Strings.isBlank(filter.channelId())) {
      var cid = filter.channelId().trim();
      if (access.restrictedChannels() != null && !access.restrictedChannels().contains(cid)) {
        return List.of();
      }
      sql.append(" AND kf.scope = 'channel' AND kf.channel_id = ?");
      params.add(cid);
    }
    KnowledgeSql.appendPrefixClause(sql, params, prefix);
    sql.append(" ORDER BY bm25(knowledge_fts), kf.updated_at DESC, kf.id DESC LIMIT ?");
    params.add(MAX_FTS_CANDIDATES);
    return db.read(() -> db.query(sql.toString(), KnowledgeSql::mapFile, params.toArray()));
  }

  private KnowledgeTypes.GrepResult scanFilesForGrep(
      KnowledgeTypes.AccessContext access,
      KnowledgeTypes.GrepRequest req,
      Pattern compiled,
      String glob,
      int context,
      int limit) {
    var matches = new ArrayList<KnowledgeTypes.GrepMatch>();
    var budget = new AtomicInteger(KnowledgeGrepOps.DEFAULT_REGEX_BUDGET);
    var scannedFiles = 0;
    long scannedBytes = 0;
    var responseChars = 0;
    var truncated = false;
    String cursor = null;

    outer:
    while (scannedFiles < MAX_GREP_FILES) {
      var batchSize = Math.min(KnowledgeListing.MAX_LIMIT, MAX_GREP_FILES - scannedFiles);
      var page =
          listing.listPlain(
              access,
              new KnowledgeTypes.ListFilter(
                  req.scope(), req.channelId(), "", glob, "", false, batchSize, cursor),
              "",
              glob,
              batchSize);
      for (var file : page.files()) {
        if (matches.size() >= limit
            || budget.get() <= 0
            || (scannedBytes + file.sizeBytes() > MAX_GREP_BYTES && scannedFiles > 0)) {
          truncated = true;
          break outer;
        }
        scannedFiles++;
        scannedBytes += file.sizeBytes();
        var hits =
            KnowledgeGrepOps.grepLines(
                blobs.text(file.contentHash()),
                req.pattern(),
                compiled,
                context,
                limit - matches.size() + 1,
                budget);
        for (var hit : hits) {
          var est = hit.estimatedChars() + file.path().length();
          if (matches.size() >= limit
              || (responseChars + est > KnowledgeGrepOps.MAX_RESPONSE_CHARS
                  && !matches.isEmpty())) {
            truncated = true;
            break outer;
          }
          responseChars += est;
          matches.add(toGrepMatch(file, hit));
        }
        if (budget.get() <= 0) {
          truncated = true;
          break outer;
        }
      }
      if (page.nextCursor().isEmpty()) {
        break;
      }
      if (scannedFiles >= MAX_GREP_FILES) {
        truncated = true;
        break;
      }
      cursor = page.nextCursor().get();
    }
    return new KnowledgeTypes.GrepResult(matches, truncated);
  }

  private static KnowledgeTypes.GrepMatch toGrepMatch(
      KnowledgeTypes.KnowledgeFile file, KnowledgeGrepOps.LineHit hit) {
    return new KnowledgeTypes.GrepMatch(
        file.id(),
        file.scope(),
        file.channelId(),
        file.path(),
        file.revision(),
        hit.line(),
        hit.text(),
        hit.before(),
        hit.after());
  }
}
