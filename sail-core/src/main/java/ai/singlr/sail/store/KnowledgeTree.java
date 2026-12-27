/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Indexed one-level folder listing ({@code depth=1}, AA3) and per-scope active file counts (AA5)
 * for Sail Knowledge &amp; Shared Memory. Uses covering composite indexes with range bounds so
 * large scopes never scan base tables.
 */
public final class KnowledgeTree {

  private static final int MAX_FOLDERS = 500;

  private final Sqlite db;

  public KnowledgeTree(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /**
   * Lists one folder level under {@code prefix} within a single {@code scope} (and {@code
   * channelId} when {@code scope == CHANNEL}): immediate child {@code folders} with recursive file
   * counts (returned on page 1 when {@code cursor} is blank) plus keyset-paged immediate {@code
   * files}.
   */
  public KnowledgeTypes.FolderListing listOneLevel(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String channelId,
      String prefix,
      int limit,
      String cursor) {
    return listOneLevel(access, scope, channelId, prefix, limit, cursor, MAX_FOLDERS);
  }

  KnowledgeTypes.FolderListing listOneLevel(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String channelId,
      String prefix,
      int limit,
      String cursor,
      int maxFolders) {
    Objects.requireNonNull(access, "access");
    Objects.requireNonNull(scope, "scope");
    var safeLimit =
        Math.clamp(
            limit <= 0 ? KnowledgeListing.DEFAULT_LIMIT : limit, 1, KnowledgeListing.MAX_LIMIT);
    var safeMaxFolders = Math.clamp(maxFolders <= 0 ? MAX_FOLDERS : maxFolders, 1, MAX_FOLDERS);
    var normPrefix = KnowledgePath.validatePrefix(prefix);
    var cid = "";
    if (scope == KnowledgePath.Scope.CHANNEL) {
      if (Strings.isBlank(channelId)) {
        throw new IllegalArgumentException("channel_id is required for channel scope.");
      }
      cid = channelId.trim();
    } else if (!Strings.isBlank(channelId)) {
      throw new IllegalArgumentException("channel_id is only valid for channel scope.");
    }
    if (scope == KnowledgePath.Scope.PERSON && !access.allowPersonScope()) {
      return new KnowledgeTypes.FolderListing(List.of(), false, List.of(), Optional.empty());
    }
    if (scope == KnowledgePath.Scope.CHANNEL
        && access.restrictedChannels() != null
        && !access.restrictedChannels().contains(cid)) {
      return new KnowledgeTypes.FolderListing(List.of(), false, List.of(), Optional.empty());
    }
    var basePrefix = normPrefix.isEmpty() ? "" : normPrefix + "/";
    var upperBound = normPrefix.isEmpty() ? "" : normPrefix + "0";
    var startOffset = basePrefix.codePointCount(0, basePrefix.length()) + 1;
    var trimmedCursor = Strings.isBlank(cursor) ? null : cursor.trim();

    var targetChannel = cid;
    return db.read(
        () -> {
          if (scope == KnowledgePath.Scope.CHANNEL
              && !isActiveChannelMember(access.personId(), targetChannel)) {
            return new KnowledgeTypes.FolderListing(List.of(), false, List.of(), Optional.empty());
          }
          var rawFolders =
              trimmedCursor == null
                  ? queryImmediateFolders(
                      access.personId(),
                      scope,
                      targetChannel,
                      basePrefix,
                      upperBound,
                      startOffset,
                      safeMaxFolders)
                  : List.<KnowledgeTypes.FolderSummary>of();
          var foldersTruncated = rawFolders.size() > safeMaxFolders;
          var folders = foldersTruncated ? rawFolders.subList(0, safeMaxFolders) : rawFolders;
          var files =
              queryImmediateFiles(
                  access.personId(),
                  scope,
                  targetChannel,
                  basePrefix,
                  upperBound,
                  startOffset,
                  trimmedCursor,
                  safeLimit);
          var hasMore = files.size() > safeLimit;
          var pageFiles = hasMore ? files.subList(0, safeLimit) : files;
          var nextCursor =
              hasMore ? Optional.of(pageFiles.getLast().id()) : Optional.<String>empty();
          return new KnowledgeTypes.FolderListing(folders, foldersTruncated, pageFiles, nextCursor);
        });
  }

  /** Returns active (non-deleted) knowledge file counts per scope visible to {@code access}. */
  public KnowledgeTypes.ScopeCounts counts(KnowledgeTypes.AccessContext access) {
    Objects.requireNonNull(access, "access");
    return db.read(
        () -> {
          var company =
              db.queryOne(
                      "SELECT COUNT(*) FROM knowledge_files"
                          + " WHERE scope = 'company' AND channel_id = '' AND deleted_at IS NULL",
                      r -> (int) r.integer(0))
                  .orElse(0);
          var person =
              access.allowPersonScope()
                  ? db.queryOne(
                          "SELECT COUNT(*) FROM knowledge_files"
                              + " WHERE scope = 'person' AND owner_id = ?1 AND deleted_at IS NULL",
                          r -> (int) r.integer(0),
                          access.personId())
                      .orElse(0)
                  : 0;
          var channels = queryChannelCounts(access);
          return new KnowledgeTypes.ScopeCounts(company, person, channels);
        });
  }

  private List<KnowledgeTypes.FolderSummary> queryImmediateFolders(
      String personId,
      KnowledgePath.Scope scope,
      String channelId,
      String basePrefix,
      String upperBound,
      int startOffset,
      int maxFolders) {
    var params = new ArrayList<Object>();
    var sql =
        new StringBuilder(
            "SELECT substr(kf.path, ?, instr(substr(kf.path, ?), '/') - 1) AS child_dir,"
                + " COUNT(*) AS cnt"
                + " FROM knowledge_files kf WHERE kf.scope = ?");
    params.add(startOffset);
    params.add(startOffset);
    params.add(scope.wire());
    appendScopeKey(sql, params, scope, channelId, personId);
    sql.append(" AND kf.deleted_at IS NULL");
    appendPathRange(sql, params, basePrefix, upperBound);
    sql.append(" AND instr(substr(kf.path, ?), '/') > 0");
    params.add(startOffset);
    sql.append(" GROUP BY child_dir ORDER BY child_dir ASC LIMIT ?");
    params.add(maxFolders + 1);
    return db.query(
        sql.toString(),
        row -> {
          var fullPath = basePrefix + row.text(0);
          var count = (int) row.integer(1);
          var prot = KnowledgePath.isReservedProtected(fullPath + "/placeholder.md");
          return new KnowledgeTypes.FolderSummary(fullPath, count, prot);
        },
        params.toArray());
  }

  private List<KnowledgeTypes.KnowledgeFile> queryImmediateFiles(
      String personId,
      KnowledgePath.Scope scope,
      String channelId,
      String basePrefix,
      String upperBound,
      int startOffset,
      String cursorId,
      int limit) {
    String cursorPath = null;
    if (cursorId != null) {
      cursorPath =
          resolveCursorPath(
              scope, channelId, personId, basePrefix, upperBound, startOffset, cursorId);
      if (cursorPath == null) {
        return List.of();
      }
    }
    var params = new ArrayList<Object>();
    var sql = new StringBuilder(KnowledgeSql.SELECT_COLS).append(" WHERE kf.scope = ?");
    params.add(scope.wire());
    appendScopeKey(sql, params, scope, channelId, personId);
    sql.append(" AND kf.deleted_at IS NULL");
    appendPathRange(sql, params, basePrefix, upperBound);
    sql.append(" AND instr(substr(kf.path, ?), '/') = 0");
    params.add(startOffset);
    if (cursorPath != null) {
      sql.append(" AND (kf.path > ? OR (kf.path = ? AND kf.id > ?))");
      params.add(cursorPath);
      params.add(cursorPath);
      params.add(cursorId);
    }
    sql.append(" ORDER BY kf.path ASC, kf.id ASC LIMIT ?");
    params.add(limit + 1);
    return db.query(sql.toString(), KnowledgeSql::mapFile, params.toArray());
  }

  private Map<String, Integer> queryChannelCounts(KnowledgeTypes.AccessContext access) {
    var restricted = access.restrictedChannels();
    if (restricted != null && restricted.isEmpty()) {
      return Map.of();
    }
    var params = new ArrayList<Object>();
    var sql =
        new StringBuilder(
            "SELECT kf.channel_id, COUNT(*) FROM knowledge_files kf"
                + " WHERE kf.scope = 'channel' AND kf.deleted_at IS NULL");
    if (restricted != null) {
      KnowledgeSql.appendChannelInClause(sql, params, restricted);
      sql.append(" AND ").append(KnowledgeSql.CHANNEL_MEMBER_EXISTS);
      params.add(access.personId());
    } else {
      sql.append(KnowledgeSql.ACTIVE_MEMBER_CHANNELS_IN);
      params.add(access.personId());
    }
    sql.append(" GROUP BY kf.channel_id ORDER BY kf.channel_id ASC");
    var out = new LinkedHashMap<String, Integer>();
    for (var entry :
        db.query(sql.toString(), r -> Map.entry(r.text(0), (int) r.integer(1)), params.toArray())) {
      out.put(entry.getKey(), entry.getValue());
    }
    return out;
  }

  private boolean isActiveChannelMember(String personId, String channelId) {
    return db.queryOne(
            "SELECT 1 FROM channel_members cm"
                + " JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL"
                + " WHERE cm.channel_id = ?1 AND cm.member_id = ?2 AND cm.left_at IS NULL",
            r -> r.integer(0),
            channelId,
            personId)
        .isPresent();
  }

  private String resolveCursorPath(
      KnowledgePath.Scope scope,
      String channelId,
      String personId,
      String basePrefix,
      String upperBound,
      int startOffset,
      String cursorId) {
    var params = new ArrayList<Object>();
    var sql =
        new StringBuilder(
            "SELECT kf.path FROM knowledge_files kf WHERE kf.id = ? AND kf.scope = ?");
    params.add(cursorId);
    params.add(scope.wire());
    appendScopeKey(sql, params, scope, channelId, personId);
    sql.append(" AND kf.deleted_at IS NULL");
    appendPathRange(sql, params, basePrefix, upperBound);
    sql.append(" AND instr(substr(kf.path, ?), '/') = 0");
    params.add(startOffset);
    return db.queryOne(sql.toString(), r -> r.text(0), params.toArray()).orElse(null);
  }

  private static void appendScopeKey(
      StringBuilder sql,
      List<Object> params,
      KnowledgePath.Scope scope,
      String channelId,
      String personId) {
    if (scope == KnowledgePath.Scope.COMPANY) {
      sql.append(" AND kf.channel_id = ''");
    } else if (scope == KnowledgePath.Scope.CHANNEL) {
      sql.append(" AND kf.channel_id = ?");
      params.add(channelId);
    } else {
      sql.append(" AND kf.owner_id = ?");
      params.add(personId);
    }
  }

  private static void appendPathRange(
      StringBuilder sql, List<Object> params, String basePrefix, String upperBound) {
    if (!basePrefix.isEmpty()) {
      sql.append(" AND kf.path >= ? AND kf.path < ?");
      params.add(basePrefix);
      params.add(upperBound);
    }
  }
}
