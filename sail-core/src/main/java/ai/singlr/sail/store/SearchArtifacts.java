/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

/**
 * Visibility-filtered FTS5 search over {@code artifacts_fts} backing {@code GET /v1/search} ({@code
 * scope=artifacts} and {@code scope=all}, T2).
 */
final class SearchArtifacts {

  record RankedArtifact(SearchStore.ArtifactHit hit, long rankKey, long updatedAtMillis) {}

  /**
   * Strict artifact visibility matching {@link SearchStore}'s active-member and non-archived
   * channel invariants:
   *
   * <ul>
   *   <li>{@code company}: visible to every authenticated caller.
   *   <li>{@code person}: visible only to {@code a.owner_id = ?2}.
   *   <li>{@code channel}: visible only to active members ({@code left_at IS NULL}) of an
   *       unarchived channel ({@code archived_at IS NULL}).
   *   <li>{@code thread}: visible only to active members of the thread's unarchived channel who
   *       satisfy {@link MessagingAccess#visible(String)}.
   * </ul>
   */
  private static final String THREAD_VISIBLE_EXISTS =
      "EXISTS ("
          + " SELECT 1 FROM threads t"
          + " JOIN channels tc ON tc.id = t.channel_id AND tc.archived_at IS NULL"
          + " JOIN channel_members tm"
          + "   ON tm.channel_id = t.channel_id AND tm.member_id = ?2 AND tm.left_at IS NULL"
          + " WHERE t.id = a.thread_id AND "
          + MessagingAccess.visible("?2")
          + ")";

  private static final String ARTIFACT_VISIBILITY_SQL =
      "(a.scope = 'company'"
          + " OR (a.scope = 'person' AND a.owner_id = ?2)"
          + " OR (a.scope = 'channel' AND EXISTS ("
          + "     SELECT 1 FROM channel_members cm"
          + "     JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL"
          + "     WHERE cm.channel_id = a.channel_id"
          + "       AND cm.member_id = ?2"
          + "       AND cm.left_at IS NULL))"
          + " OR (a.scope = 'thread' AND "
          + THREAD_VISIBLE_EXISTS
          + "))";

  static final String BASE_QUERY_SQL =
      "WITH hits AS ("
          + " SELECT rowid AS fts_rowid,"
          + "        CAST(ROUND(bm25(artifacts_fts) * 1000000) AS INTEGER) AS rank_key"
          + " FROM artifacts_fts"
          + " WHERE artifacts_fts MATCH ?1"
          + ")"
          + " SELECT a.id, a.title, a.kind, a.mime_type, a.filename, a.content_hash,"
          + "        a.size_bytes, a.scope, c.id, c.name,"
          + "        CASE"
          + "          WHEN a.scope = 'thread' THEN a.thread_id"
          + "          WHEN a.scope = 'person' AND a.thread_id IS NOT NULL AND "
          + THREAD_VISIBLE_EXISTS
          + "            THEN a.thread_id"
          + "          ELSE NULL"
          + "        END,"
          + "        a.owner_id, a.created_by, a.workspace_path, a.source_url,"
          + "        a.created_at, a.updated_at, hits.rank_key"
          + " FROM hits"
          + " JOIN artifacts_fts_map fm ON fm.fts_rowid = hits.fts_rowid"
          + " JOIN artifacts a ON a.id = fm.artifact_id"
          + " LEFT JOIN channel_members acm"
          + "   ON acm.channel_id = a.channel_id AND acm.member_id = ?2 AND acm.left_at IS NULL"
          + " LEFT JOIN channels c ON c.id = acm.channel_id AND c.archived_at IS NULL"
          + " WHERE "
          + ARTIFACT_VISIBILITY_SQL;

  private SearchArtifacts() {}

  static List<RankedArtifact> query(
      Sqlite db,
      String ftsQuery,
      List<String> tokens,
      String personId,
      String channelId,
      SearchQuery.ArtifactCursor cursor,
      int limit) {
    var sql = new StringBuilder(BASE_QUERY_SQL);
    var params = new ArrayList<Object>();
    params.add(ftsQuery);
    params.add(personId);
    if (channelId != null) {
      params.add(channelId);
      sql.append(" AND a.scope != 'company' AND a.channel_id = ?").append(params.size());
    }
    if (cursor != null) {
      var r = params.size() + 1;
      var u = r + 1;
      var aid = r + 2;
      params.add(cursor.rankKey());
      params.add(cursor.updatedAtMillis());
      params.add(cursor.artifactId());
      sql.append(" AND (hits.rank_key > ?")
          .append(r)
          .append(" OR (hits.rank_key = ?")
          .append(r)
          .append(" AND (a.updated_at < ?")
          .append(u)
          .append(" OR (a.updated_at = ?")
          .append(u)
          .append(" AND a.id < ?")
          .append(aid)
          .append("))))");
    }
    params.add(limit);
    sql.append(" ORDER BY hits.rank_key ASC, a.updated_at DESC, a.id DESC LIMIT ?")
        .append(params.size());
    return db.query(sql.toString(), row -> mapRow(row, tokens), params.toArray());
  }

  private static RankedArtifact mapRow(Sqlite.Row row, List<String> tokens) {
    var scope = ArtifactKinds.Scope.parse(row.text(7));
    var title = row.text(1);
    var filename = row.text(4);
    var snippetSource = pickSnippetSource(title, filename, tokens);
    var snippet = SearchSnippet.format(snippetSource, tokens);
    var matches = SearchHighlights.matchRanges(snippet, tokens);

    // Scope-safe metadata redaction: COMPANY omits channel/thread; CHANNEL omits thread;
    // PERSON only exposes channel/thread when the caller still holds active visibility (gated in
    // SQL via acm/c and THREAD_VISIBLE_EXISTS).
    var visibleChannelId = scope == ArtifactKinds.Scope.COMPANY ? null : row.text(8);
    var visibleChannelName = visibleChannelId == null ? null : row.text(9);
    var visibleThreadId = row.text(10);
    var updatedAtMillis = row.integer(16);
    var hit =
        new SearchStore.ArtifactHit(
            row.text(0),
            title,
            ArtifactKinds.Kind.parse(row.text(2)),
            row.text(3),
            filename,
            row.text(5),
            row.integer(6),
            scope,
            visibleChannelId,
            visibleChannelName,
            visibleThreadId,
            row.text(11),
            row.text(12),
            row.text(13),
            row.text(14),
            Instant.ofEpochMilli(row.integer(15)),
            Instant.ofEpochMilli(updatedAtMillis),
            snippet,
            matches);
    return new RankedArtifact(hit, row.integer(17), updatedAtMillis);
  }

  private static String pickSnippetSource(String title, String filename, List<String> tokens) {
    if (SearchHighlights.firstMatchStart(title, tokens) >= 0) {
      return title;
    }
    if (filename != null && SearchHighlights.firstMatchStart(filename, tokens) >= 0) {
      return filename;
    }
    return title == null ? "" : title;
  }
}
