/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/** Indexed per-scope listing with SQL prefix and keyset cursor pushdown. */
final class KnowledgeListing {

  static final int DEFAULT_LIMIT = 50;
  static final int MAX_LIMIT = 200;

  private record CursorKey(KnowledgePath.Scope scope, String channelId, String path, String id) {}

  private final Sqlite db;
  private final KnowledgeQueries queries;

  KnowledgeListing(Sqlite db, KnowledgeQueries queries) {
    this.db = db;
    this.queries = queries;
  }

  KnowledgeTypes.ListPage listPlain(
      KnowledgeTypes.AccessContext access,
      KnowledgeTypes.ListFilter filter,
      String prefix,
      String glob,
      int limit) {
    var requestedChannel = Strings.isBlank(filter.channelId()) ? "" : filter.channelId().trim();
    var cursorKey = resolveCursor(access, filter.cursor(), filter.includeDeleted());
    if (!Strings.isBlank(filter.cursor()) && cursorKey == null) {
      return new KnowledgeTypes.ListPage(List.of(), Optional.empty());
    }
    var scopes = resolveOrderedScopes(access, filter.scope(), requestedChannel);
    var collected = new ArrayList<KnowledgeTypes.KnowledgeFile>(limit + 1);
    for (var scope : scopes) {
      if (collected.size() > limit) {
        break;
      }
      if (cursorKey != null && scope.wire().compareTo(cursorKey.scope().wire()) < 0) {
        continue;
      }
      var scopeCursor = cursorKey != null && scope == cursorKey.scope() ? cursorKey : null;
      collectFromScope(
          access,
          scope,
          requestedChannel,
          prefix,
          glob,
          filter.includeDeleted(),
          scopeCursor,
          limit + 1,
          collected);
    }
    return KnowledgeSql.toPage(collected, limit);
  }

  private void collectFromScope(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String requestedChannel,
      String prefix,
      String glob,
      boolean includeDeleted,
      CursorKey startAfter,
      int targetCount,
      List<KnowledgeTypes.KnowledgeFile> out) {
    var batchSize =
        glob.isEmpty() ? targetCount - out.size() : Math.max(64, targetCount - out.size());
    var cursor = startAfter;
    while (out.size() < targetCount) {
      var batch =
          queryScopeBatch(
              access, scope, requestedChannel, prefix, includeDeleted, cursor, batchSize);
      if (batch.isEmpty()) {
        break;
      }
      for (var file : batch) {
        if (!glob.isEmpty() && !KnowledgePath.matchesGlob(file.path(), glob)) {
          continue;
        }
        out.add(file);
        if (out.size() >= targetCount) {
          return;
        }
      }
      if (batch.size() < batchSize) {
        break;
      }
      var last = batch.getLast();
      cursor = new CursorKey(last.scope(), last.channelId(), last.path(), last.id());
    }
  }

  private List<KnowledgeTypes.KnowledgeFile> queryScopeBatch(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String requestedChannel,
      String prefix,
      boolean includeDeleted,
      CursorKey after,
      int batchSize) {
    var sql = new StringBuilder(KnowledgeSql.SELECT_COLS).append(" WHERE kf.scope = ?");
    var params = new ArrayList<Object>();
    params.add(scope.wire());
    if (scope == KnowledgePath.Scope.COMPANY) {
      sql.append(" AND kf.channel_id = ''");
    } else if (scope == KnowledgePath.Scope.PERSON) {
      sql.append(" AND kf.owner_id = ?");
      params.add(access.personId());
    } else if (!appendChannelPredicates(sql, params, access, requestedChannel)) {
      return List.of();
    }
    sql.append(includeDeleted ? " AND kf.deleted_at IS NOT NULL" : " AND kf.deleted_at IS NULL");
    KnowledgeSql.appendPrefixClause(sql, params, prefix);
    appendKeysetCursor(sql, params, scope, after);
    sql.append(
        scope == KnowledgePath.Scope.CHANNEL
            ? " ORDER BY kf.channel_id ASC, kf.path ASC, kf.id ASC LIMIT ?"
            : " ORDER BY kf.path ASC, kf.id ASC LIMIT ?");
    params.add(batchSize);
    return db.read(() -> db.query(sql.toString(), KnowledgeSql::mapFile, params.toArray()));
  }

  private boolean appendChannelPredicates(
      StringBuilder sql,
      List<Object> params,
      KnowledgeTypes.AccessContext access,
      String requestedChannel) {
    if (!requestedChannel.isEmpty()) {
      if (access.restrictedChannels() != null
          && !access.restrictedChannels().contains(requestedChannel)) {
        return false;
      }
      sql.append(" AND kf.channel_id = ? AND ").append(KnowledgeSql.CHANNEL_MEMBER_EXISTS);
      params.add(requestedChannel);
      params.add(access.personId());
      return true;
    }
    var restricted = access.restrictedChannels();
    if (restricted != null) {
      if (restricted.isEmpty()) {
        return false;
      }
      KnowledgeSql.appendChannelInClause(sql, params, restricted);
      sql.append(" AND ").append(KnowledgeSql.CHANNEL_MEMBER_EXISTS);
      params.add(access.personId());
      return true;
    }
    sql.append(
        " AND kf.channel_id IN ("
            + " SELECT cm.channel_id FROM channel_members cm"
            + " JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL"
            + " WHERE cm.member_id = ? AND cm.left_at IS NULL)");
    params.add(access.personId());
    return true;
  }

  private CursorKey resolveCursor(
      KnowledgeTypes.AccessContext access, String rawCursor, boolean includeDeleted) {
    if (Strings.isBlank(rawCursor)) {
      return null;
    }
    return queries
        .findByIdVisible(access, rawCursor.trim(), includeDeleted)
        .map(f -> new CursorKey(f.scope(), f.channelId(), f.path(), f.id()))
        .orElse(null);
  }

  private static List<KnowledgePath.Scope> resolveOrderedScopes(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope requestedScope,
      String requestedChannel) {
    if (!requestedChannel.isEmpty()) {
      return requestedScope == null || requestedScope == KnowledgePath.Scope.CHANNEL
          ? List.of(KnowledgePath.Scope.CHANNEL)
          : List.of();
    }
    if (requestedScope != null) {
      return List.of(requestedScope);
    }
    return access.allowPersonScope()
        ? List.of(
            KnowledgePath.Scope.CHANNEL, KnowledgePath.Scope.COMPANY, KnowledgePath.Scope.PERSON)
        : List.of(KnowledgePath.Scope.CHANNEL, KnowledgePath.Scope.COMPANY);
  }

  private static void appendKeysetCursor(
      StringBuilder sql, List<Object> params, KnowledgePath.Scope scope, CursorKey after) {
    if (after == null) {
      return;
    }
    if (scope == KnowledgePath.Scope.CHANNEL) {
      sql.append(
          " AND (kf.channel_id > ? OR (kf.channel_id = ? AND kf.path > ?)"
              + " OR (kf.channel_id = ? AND kf.path = ? AND kf.id > ?))");
      params.add(after.channelId());
      params.add(after.channelId());
      params.add(after.path());
      params.add(after.channelId());
      params.add(after.path());
      params.add(after.id());
    } else {
      sql.append(" AND (kf.path > ? OR (kf.path = ? AND kf.id > ?))");
      params.add(after.path());
      params.add(after.path());
      params.add(after.id());
    }
  }
}
