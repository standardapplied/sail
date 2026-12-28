/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import java.util.List;
import java.util.Optional;
import java.util.Set;

/** Shared SQL projection, visibility predicate, and row-mapping helpers for knowledge queries. */
final class KnowledgeSql {

  static final String SELECT_COLS =
      """
      SELECT kf.id, kf.scope, kf.channel_id, kf.owner_id, kf.path, kf.content_hash,
             kf.size_bytes, kf.line_count, kf.revision, kf.protected,
             kf.created_by,
             COALESCE(NULLIF(TRIM(fc.display_name), ''), fc.handle, NULLIF(TRIM(rc.name), ''), rc.slug),
             kf.created_at,
             kf.updated_by,
             COALESCE(NULLIF(TRIM(fu.display_name), ''), fu.handle, NULLIF(TRIM(ru.name), ''), ru.slug),
             kf.updated_at, kf.deleted_at
      FROM knowledge_files kf
      LEFT JOIN fdes fc ON fc.id = kf.created_by
      LEFT JOIN routines rc ON rc.id = kf.created_by
      LEFT JOIN fdes fu ON fu.id = kf.updated_by
      LEFT JOIN routines ru ON ru.id = kf.updated_by""";

  static final String CHANNEL_MEMBER_EXISTS =
      "EXISTS ("
          + " SELECT 1 FROM channel_members cm"
          + " JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL"
          + " WHERE cm.channel_id = kf.channel_id"
          + "   AND cm.member_id = ?"
          + "   AND cm.left_at IS NULL)";

  static final String ACTIVE_MEMBER_CHANNELS_IN =
      " AND kf.channel_id IN ("
          + " SELECT cm.channel_id FROM channel_members cm"
          + " JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL"
          + " WHERE cm.member_id = ? AND cm.left_at IS NULL)";

  private KnowledgeSql() {}

  static void appendPrefixClause(StringBuilder sql, List<Object> params, String prefix) {
    if (prefix.isEmpty()) {
      return;
    }
    sql.append(" AND (kf.path = ? OR kf.path LIKE ? ESCAPE '\\')");
    params.add(prefix);
    params.add(prefix.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "/%");
  }

  static KnowledgeTypes.ListPage toPage(List<KnowledgeTypes.KnowledgeFile> collected, int limit) {
    var hasMore = collected.size() > limit;
    var pageItems = hasMore ? collected.subList(0, limit) : collected;
    var nextCursor = hasMore ? Optional.of(pageItems.getLast().id()) : Optional.<String>empty();
    return new KnowledgeTypes.ListPage(pageItems, nextCursor);
  }

  static void appendVisibilityClause(
      StringBuilder sql, List<Object> params, KnowledgeTypes.AccessContext access) {
    sql.append("(kf.scope = 'company'");
    if (access.allowPersonScope()) {
      sql.append(" OR (kf.scope = 'person' AND kf.owner_id = ?)");
      params.add(access.personId());
    }
    var restricted = access.restrictedChannels();
    if (restricted == null) {
      sql.append(" OR (kf.scope = 'channel' AND ").append(CHANNEL_MEMBER_EXISTS).append(")");
      params.add(access.personId());
    } else if (!restricted.isEmpty()) {
      sql.append(" OR (kf.scope = 'channel'");
      appendChannelInClause(sql, params, restricted);
      sql.append(" AND ").append(CHANNEL_MEMBER_EXISTS).append(")");
      params.add(access.personId());
    }
    sql.append(')');
  }

  static void appendChannelInClause(StringBuilder sql, List<Object> params, Set<String> channels) {
    sql.append(" AND kf.channel_id IN (");
    var sorted = channels.stream().sorted().toList();
    for (var i = 0; i < sorted.size(); i++) {
      if (i > 0) {
        sql.append(", ");
      }
      sql.append('?');
      params.add(sorted.get(i));
    }
    sql.append(')');
  }

  static boolean channelPermitted(
      KnowledgeTypes.AccessContext access, KnowledgeTypes.KnowledgeFile file) {
    if (file.scope() != KnowledgePath.Scope.CHANNEL || access.restrictedChannels() == null) {
      return true;
    }
    return access.restrictedChannels().contains(file.channelId());
  }

  static KnowledgeTypes.KnowledgeFile mapFile(Sqlite.Row row) {
    var createdBy = row.text(10);
    var updatedBy = row.text(13);
    return new KnowledgeTypes.KnowledgeFile(
        row.text(0),
        KnowledgePath.Scope.parse(row.text(1)),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(5),
        row.integer(6),
        (int) row.integer(7),
        (int) row.integer(8),
        row.integer(9) != 0,
        createdBy,
        resolveActorName(createdBy, row.text(11)),
        row.instant(12),
        updatedBy,
        resolveActorName(updatedBy, row.text(14)),
        row.instant(15),
        row.instant(16));
  }

  static KnowledgeTypes.Revision mapRevision(Sqlite.Row row) {
    var authorId = row.text(5);
    var authorKind = row.text(7);
    var authorName = resolveActorName(authorId, row.text(6));
    return new KnowledgeTypes.Revision(
        row.text(0),
        (int) row.integer(1),
        row.text(2),
        row.integer(3),
        (int) row.integer(4),
        authorId,
        authorName,
        authorKind,
        row.text(8),
        row.instant(9));
  }

  static void requireTxAccess(
      Sqlite db,
      KnowledgePath.Scope scope,
      String channelId,
      String ownerId,
      String actorId,
      boolean mayModifyProtected,
      boolean touchesProtected,
      String actionLabel) {
    var isPerson = actorId != null && actorId.startsWith("fde_");
    if (scope == KnowledgePath.Scope.CHANNEL) {
      var permitted =
          isPerson
              ? db.queryOne(
                      "SELECT 1 FROM channel_members cm"
                          + " JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL"
                          + " WHERE cm.channel_id = ?1 AND cm.member_id = ?2 AND cm.left_at IS NULL",
                      r -> r.integer(0),
                      channelId,
                      actorId)
                  .isPresent()
              : db.queryOne(
                      "SELECT 1 FROM channels WHERE id = ?1 AND archived_at IS NULL",
                      r -> r.integer(0),
                      channelId)
                  .isPresent();
      if (!permitted) {
        throw MessagingNotFoundException.knowledgeFile();
      }
    } else if (isPerson && scope == KnowledgePath.Scope.PERSON && !actorId.equals(ownerId)) {
      throw MessagingNotFoundException.knowledgeFile();
    }
    if (touchesProtected) {
      var allowed =
          mayModifyProtected
              && (!isPerson
                  || db.queryOne("SELECT role FROM fdes WHERE id = ?1", r -> r.text(0), actorId)
                      .map("admin"::equals)
                      .orElse(false));
      if (!allowed) {
        throw new MessagingRefusedException(
            "Only company admins may " + actionLabel + " protected knowledge files.");
      }
    }
  }

  static String resolveActorName(String actorId, String sqlName) {
    if (!Strings.isBlank(sqlName) || Strings.isBlank(actorId)) {
      return sqlName;
    }
    if ("helios".equals(actorId)) {
      return "Helios";
    }
    return Harnesses.find(actorId).map(Harness::displayName).orElse(null);
  }
}
