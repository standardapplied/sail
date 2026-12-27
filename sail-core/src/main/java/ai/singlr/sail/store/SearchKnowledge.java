/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;

/**
 * Visibility-filtered FTS5 search over {@code knowledge_fts} + {@code knowledge_fts_map} backing
 * {@code GET /v1/search} ({@code scope=knowledge} and {@code scope=all}).
 */
final class SearchKnowledge {

  private static final Base64.Encoder ENCODER = Base64.getUrlEncoder().withoutPadding();
  private static final Base64.Decoder DECODER = Base64.getUrlDecoder();

  record KnowledgeCursor(long rankKey, long updatedAtMillis, String fileId) {}

  record RankedKnowledge(SearchStore.KnowledgeHit hit, long rankKey, long updatedAtMillis) {}

  static final String BASE_QUERY_SQL =
      "WITH hits AS ("
          + " SELECT rowid AS fts_rowid,"
          + "        CAST(ROUND(bm25(knowledge_fts) * 1000000) AS INTEGER) AS rank_key,"
          + "        snippet(knowledge_fts, 1, '', '', '…', 32) AS body_snippet"
          + " FROM knowledge_fts"
          + " WHERE knowledge_fts MATCH ?1"
          + ")"
          + " SELECT kf.id, kf.scope, kf.channel_id, c.name, kf.owner_id, kf.path,"
          + "        kf.size_bytes, kf.line_count, kf.revision, kf.protected,"
          + "        kf.updated_by,"
          + " COALESCE(NULLIF(TRIM(fu.display_name), ''), fu.handle,"
          + " NULLIF(TRIM(ru.name), ''), ru.slug),"
          + "        kf.updated_at, hits.rank_key, hits.body_snippet"
          + " FROM hits"
          + " JOIN knowledge_fts_map fm ON fm.fts_rowid = hits.fts_rowid"
          + " JOIN knowledge_files kf ON kf.id = fm.file_id"
          + " LEFT JOIN channels c ON c.id = kf.channel_id AND c.archived_at IS NULL"
          + " LEFT JOIN fdes fu ON fu.id = kf.updated_by"
          + " LEFT JOIN routines ru ON ru.id = kf.updated_by"
          + " WHERE kf.deleted_at IS NULL"
          + "   AND (kf.scope = 'company'"
          + "        OR (kf.scope = 'person' AND kf.owner_id = ?2)"
          + "        OR (kf.scope = 'channel' AND EXISTS ("
          + "              SELECT 1 FROM channel_members cm"
          + "              JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL"
          + "              WHERE cm.channel_id = kf.channel_id"
          + "                AND cm.member_id = ?2"
          + "                AND cm.left_at IS NULL)))";

  private SearchKnowledge() {}

  static String encodeCursor(KnowledgeCursor cursor) {
    var raw = "s4." + cursor.rankKey() + "." + cursor.updatedAtMillis() + "." + cursor.fileId();
    return ENCODER.encodeToString(raw.getBytes(StandardCharsets.US_ASCII));
  }

  static KnowledgeCursor decodeCursor(String token) {
    try {
      var decoded = new String(DECODER.decode(token), StandardCharsets.US_ASCII);
      if (!decoded.startsWith("s4.")) {
        throw invalidCursor();
      }
      var parts = decoded.substring(3).split("\\.", 3);
      if (parts.length != 3) {
        throw invalidCursor();
      }
      var rankKey = Long.parseLong(parts[0]);
      var updatedAtMillis = Long.parseLong(parts[1]);
      var fileId = parts[2];
      if (!fileId.startsWith("knw_")) {
        throw invalidCursor();
      }
      Ids.requireUuid(fileId.substring(4));
      if (updatedAtMillis < 0L) {
        throw invalidCursor();
      }
      var parsed = new KnowledgeCursor(rankKey, updatedAtMillis, fileId);
      if (!encodeCursor(parsed).equals(token)) {
        throw invalidCursor();
      }
      return parsed;
    } catch (IllegalArgumentException e) {
      throw new IllegalArgumentException("Page token must be a valid opaque cursor.", e);
    }
  }

  private static IllegalArgumentException invalidCursor() {
    return new IllegalArgumentException("Page token must be a valid opaque cursor.");
  }

  static List<RankedKnowledge> query(
      Sqlite db,
      String ftsQuery,
      List<String> tokens,
      String personId,
      String channelId,
      KnowledgeCursor cursor,
      int limit) {
    var sql = new StringBuilder(BASE_QUERY_SQL);
    var params = new ArrayList<Object>();
    params.add(ftsQuery);
    params.add(personId);
    if (channelId != null) {
      params.add(channelId);
      sql.append(" AND kf.scope = 'channel' AND kf.channel_id = ?").append(params.size());
    }
    if (cursor != null) {
      var r = params.size() + 1;
      var u = r + 1;
      var kid = r + 2;
      params.add(cursor.rankKey());
      params.add(cursor.updatedAtMillis());
      params.add(cursor.fileId());
      sql.append(" AND (hits.rank_key > ?")
          .append(r)
          .append(" OR (hits.rank_key = ?")
          .append(r)
          .append(" AND (kf.updated_at < ?")
          .append(u)
          .append(" OR (kf.updated_at = ?")
          .append(u)
          .append(" AND kf.id < ?")
          .append(kid)
          .append("))))");
    }
    params.add(limit);
    sql.append(" ORDER BY hits.rank_key ASC, kf.updated_at DESC, kf.id DESC LIMIT ?")
        .append(params.size());
    return db.query(sql.toString(), row -> mapRow(row, tokens), params.toArray());
  }

  private static RankedKnowledge mapRow(Sqlite.Row row, List<String> tokens) {
    var scope = KnowledgePath.Scope.parse(row.text(1));
    var path = row.text(5);
    var bodySnippet = row.text(14);
    var snippetSource = pickSnippetSource(bodySnippet, path, tokens);
    var snippet = SearchSnippet.format(snippetSource, tokens);
    var matches = SearchHighlights.matchRanges(snippet, tokens);

    var visibleChannelId = scope == KnowledgePath.Scope.CHANNEL ? row.text(2) : null;
    var visibleChannelName = visibleChannelId == null ? null : row.text(3);
    var visibleOwnerId = scope == KnowledgePath.Scope.PERSON ? row.text(4) : null;
    var isProtected = row.integer(9) != 0 || KnowledgePath.isReservedProtected(path);
    var updatedAtMillis = row.integer(12);
    var hit =
        new SearchStore.KnowledgeHit(
            row.text(0),
            scope,
            visibleChannelId,
            visibleChannelName,
            visibleOwnerId,
            path,
            row.integer(6),
            (int) row.integer(7),
            (int) row.integer(8),
            isProtected,
            row.text(10),
            KnowledgeSql.resolveActorName(row.text(10), row.text(11)),
            Instant.ofEpochMilli(updatedAtMillis),
            snippet,
            matches);
    return new RankedKnowledge(hit, row.integer(13), updatedAtMillis);
  }

  private static String pickSnippetSource(String body, String path, List<String> tokens) {
    if (body != null && SearchHighlights.firstMatchStart(body, tokens) >= 0) {
      return body;
    }
    return path == null ? "" : path;
  }
}
