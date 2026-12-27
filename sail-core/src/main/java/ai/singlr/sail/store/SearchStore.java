/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.harness.Harnesses;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.Optional;

/**
 * Visibility-filtered full-text search across external-content FTS5 tables ({@code messages_fts},
 * {@code threads_fts}, {@code artifacts_fts}) and active people ({@code fdes}) backing {@code GET
 * /v1/search} (K5g, T1–T5).
 */
public final class SearchStore {

  public static final int MIN_QUERY_CHARS = 2;
  public static final int MAX_QUERY_CHARS = 200;
  public static final int DEFAULT_LIMIT = 20;
  public static final int MAX_LIMIT = 50;

  /** Which entity buckets {@code GET /v1/search} queries. */
  public enum Scope {
    ALL("all"),
    MESSAGES("messages"),
    THREADS("threads"),
    PEOPLE("people"),
    ARTIFACTS("artifacts"),
    KNOWLEDGE("knowledge");

    private final String wire;

    Scope(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Scope parse(String raw) {
      if (raw == null) {
        return ALL;
      }
      return Arrays.stream(values())
          .filter(value -> value.wire.equals(raw))
          .findFirst()
          .orElseThrow(
              () ->
                  new IllegalArgumentException(
                      "scope must be one of: all, messages, threads, people, artifacts,"
                          + " knowledge."));
    }
  }

  /** UTF-16 code-unit range inside a hit's {@code snippet} matching a query word (T5). */
  public record MatchRange(int start, int length) {}

  public record MessageHit(
      String id,
      String threadId,
      String channelId,
      String channelName,
      String threadTitle,
      long seq,
      String authorId,
      String authorName,
      String authorKind,
      String text,
      String snippet,
      List<MatchRange> matches,
      Instant at) {
    public MessageHit {
      matches = List.copyOf(matches);
    }
  }

  public record ThreadHit(
      String id,
      String channelId,
      String channelName,
      String title,
      String snippet,
      List<MatchRange> matches,
      long activity,
      Instant lastAt,
      ThreadStore.Visibility visibility) {
    public ThreadHit {
      matches = List.copyOf(matches);
    }
  }

  public record PersonHit(String id, String handle, String name) {}

  public record ArtifactHit(
      String id,
      String title,
      ArtifactKinds.Kind kind,
      String mimeType,
      String filename,
      String contentHash,
      long sizeBytes,
      ArtifactKinds.Scope scope,
      String channelId,
      String channelName,
      String threadId,
      String ownerId,
      String createdBy,
      String workspacePath,
      String sourceUrl,
      Instant createdAt,
      Instant updatedAt,
      String snippet,
      List<MatchRange> matches) {
    public ArtifactHit {
      matches = List.copyOf(matches);
    }
  }

  public record KnowledgeHit(
      String id,
      KnowledgePath.Scope scope,
      String channelId,
      String channelName,
      String ownerId,
      String path,
      long sizeBytes,
      int lineCount,
      int revision,
      boolean isProtected,
      String updatedBy,
      String updatedByName,
      Instant updatedAt,
      String snippet,
      List<MatchRange> matches) {
    public KnowledgeHit {
      matches = List.copyOf(matches);
    }
  }

  /** Whether more hits exist past {@code limit} for each entity kind (T3). */
  public record More(
      boolean messages, boolean threads, boolean people, boolean artifacts, boolean knowledge) {
    public More(boolean messages, boolean threads, boolean people, boolean artifacts) {
      this(messages, threads, people, artifacts, false);
    }
  }

  public record Result(
      String query,
      List<MessageHit> messages,
      List<ThreadHit> threads,
      List<PersonHit> people,
      List<ArtifactHit> artifacts,
      List<KnowledgeHit> knowledge,
      More more,
      Optional<String> next) {

    public Result {
      messages = List.copyOf(messages);
      threads = List.copyOf(threads);
      people = List.copyOf(people);
      artifacts = List.copyOf(artifacts);
      knowledge = List.copyOf(knowledge);
      Objects.requireNonNull(more, "more");
    }
  }

  private record RankedMessage(MessageHit hit, long rankKey, long atMillis) {}

  private record RankedThread(ThreadHit hit, long rankKey) {}

  private SearchStore() {}

  static String toFtsQuery(String query) {
    return SearchQuery.toFtsQuery(query);
  }

  /**
   * Executes one visibility-filtered search snapshot for {@code personId}, returning results paired
   * with the stream cursor of the same read transaction.
   */
  public static Positioned<Result> search(
      Sqlite db,
      StreamLog streamLog,
      String personId,
      String rawQuery,
      Scope scope,
      String channelId,
      Integer rawLimit,
      String beforeToken) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(streamLog, "streamLog");
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(scope, "scope");
    var query = SearchQuery.requireQuery(rawQuery);
    var limit = SearchQuery.requireLimit(rawLimit);
    if (channelId != null) {
      MessagingLimits.requireChannelId(channelId);
    }
    SearchQuery.MessageCursor msgCursor = null;
    SearchQuery.ThreadCursor threadCursor = null;
    SearchQuery.ArtifactCursor artifactCursor = null;
    SearchKnowledge.KnowledgeCursor knowledgeCursor = null;
    if (beforeToken != null) {
      if (scope == Scope.MESSAGES) {
        msgCursor = SearchQuery.decodeMessageCursor(beforeToken);
      } else if (scope == Scope.THREADS) {
        threadCursor = SearchQuery.decodeThreadCursor(beforeToken);
      } else if (scope == Scope.ARTIFACTS) {
        artifactCursor = SearchQuery.decodeArtifactCursor(beforeToken);
      } else if (scope == Scope.KNOWLEDGE) {
        knowledgeCursor = SearchKnowledge.decodeCursor(beforeToken);
      } else {
        throw new IllegalArgumentException(
            "before cursor is supported only with scope=messages, scope=threads, scope=artifacts,"
                + " or scope=knowledge.");
      }
    }
    var tokens = SearchQuery.extractTokens(query);
    var ftsQuery = SearchQuery.toFtsQuery(tokens);
    var finalMsgCursor = msgCursor;
    var finalThreadCursor = threadCursor;
    var finalArtifactCursor = artifactCursor;
    var finalKnowledgeCursor = knowledgeCursor;
    return db.read(
        () -> {
          if (channelId != null) {
            new MessagingAccess(db).requireChannelMember(personId, channelId);
          }
          var position = streamLog.position();
          var messages = List.<MessageHit>of();
          var threads = List.<ThreadHit>of();
          var people = List.<PersonHit>of();
          var artifacts = List.<ArtifactHit>of();
          var knowledge = List.<KnowledgeHit>of();
          var moreMessages = false;
          var moreThreads = false;
          var morePeople = false;
          var moreArtifacts = false;
          var moreKnowledge = false;
          var next = Optional.<String>empty();

          if ((scope == Scope.ALL || scope == Scope.MESSAGES) && ftsQuery != null) {
            var ranked =
                queryMessages(db, ftsQuery, tokens, personId, channelId, finalMsgCursor, limit + 1);
            moreMessages = ranked.size() > limit;
            var page = moreMessages ? ranked.subList(0, limit) : ranked;
            messages = page.stream().map(RankedMessage::hit).toList();
            if (moreMessages && scope == Scope.MESSAGES) {
              var last = page.getLast();
              next =
                  Optional.of(
                      SearchQuery.encodeMessageCursor(
                          new SearchQuery.MessageCursor(
                              last.rankKey(),
                              last.atMillis(),
                              last.hit().threadId(),
                              last.hit().seq())));
            }
          }

          if ((scope == Scope.ALL || scope == Scope.THREADS) && ftsQuery != null) {
            var ranked =
                queryThreads(
                    db, ftsQuery, tokens, personId, channelId, finalThreadCursor, limit + 1);
            moreThreads = ranked.size() > limit;
            var page = moreThreads ? ranked.subList(0, limit) : ranked;
            threads = page.stream().map(RankedThread::hit).toList();
            if (moreThreads && scope == Scope.THREADS) {
              var last = page.getLast();
              next =
                  Optional.of(
                      SearchQuery.encodeThreadCursor(
                          new SearchQuery.ThreadCursor(
                              last.rankKey(), last.hit().activity(), last.hit().id())));
            }
          }

          if (scope == Scope.ALL || scope == Scope.PEOPLE) {
            var fetched = queryPeople(db, query, channelId, limit + 1);
            morePeople = fetched.size() > limit;
            people = morePeople ? fetched.subList(0, limit) : fetched;
          }

          if ((scope == Scope.ALL || scope == Scope.ARTIFACTS) && ftsQuery != null) {
            var ranked =
                SearchArtifacts.query(
                    db, ftsQuery, tokens, personId, channelId, finalArtifactCursor, limit + 1);
            moreArtifacts = ranked.size() > limit;
            var page = moreArtifacts ? ranked.subList(0, limit) : ranked;
            artifacts = page.stream().map(SearchArtifacts.RankedArtifact::hit).toList();
            if (moreArtifacts && scope == Scope.ARTIFACTS) {
              var last = page.getLast();
              next =
                  Optional.of(
                      SearchQuery.encodeArtifactCursor(
                          new SearchQuery.ArtifactCursor(
                              last.rankKey(), last.updatedAtMillis(), last.hit().id())));
            }
          }

          if ((scope == Scope.ALL || scope == Scope.KNOWLEDGE) && ftsQuery != null) {
            var ranked =
                SearchKnowledge.query(
                    db, ftsQuery, tokens, personId, channelId, finalKnowledgeCursor, limit + 1);
            moreKnowledge = ranked.size() > limit;
            var page = moreKnowledge ? ranked.subList(0, limit) : ranked;
            knowledge = page.stream().map(SearchKnowledge.RankedKnowledge::hit).toList();
            if (moreKnowledge && scope == Scope.KNOWLEDGE) {
              var last = page.getLast();
              next =
                  Optional.of(
                      SearchKnowledge.encodeCursor(
                          new SearchKnowledge.KnowledgeCursor(
                              last.rankKey(), last.updatedAtMillis(), last.hit().id())));
            }
          }

          var more = new More(moreMessages, moreThreads, morePeople, moreArtifacts, moreKnowledge);
          return new Positioned<>(
              new Result(query, messages, threads, people, artifacts, knowledge, more, next),
              position);
        });
  }

  static final String MESSAGES_BASE_QUERY_SQL =
      "WITH hits AS ("
          + " SELECT rowid AS fts_rowid,"
          + "        CAST(ROUND(bm25(messages_fts) * 1000000) AS INTEGER) AS rank_key"
          + " FROM messages_fts"
          + " WHERE messages_fts MATCH ?1"
          + ")"
          + " SELECT m.thread_id, t.channel_id, c.name, t.title, m.seq, m.author_id,"
          + "        m.text, m.at, hits.rank_key,"
          + "        f.id, f.display_name, f.handle,"
          + "        r.id, r.name, r.slug"
          + " FROM hits"
          + " JOIN messages_fts_map fm ON fm.fts_rowid = hits.fts_rowid"
          + " JOIN messages m ON m.thread_id = fm.thread_id AND m.seq = fm.seq"
          + " JOIN threads t ON t.id = m.thread_id"
          + " JOIN channels c ON c.id = t.channel_id AND c.archived_at IS NULL"
          + " JOIN channel_members cm"
          + "   ON cm.channel_id = t.channel_id AND cm.member_id = ?2 AND cm.left_at IS NULL"
          + " LEFT JOIN fdes f ON f.id = m.author_id"
          + " LEFT JOIN routines r ON r.id = m.author_id"
          + " WHERE "
          + MessagingAccess.visible("?2");

  private static List<RankedMessage> queryMessages(
      Sqlite db,
      String ftsQuery,
      List<String> tokens,
      String personId,
      String channelId,
      SearchQuery.MessageCursor cursor,
      int limit) {
    var sql = new StringBuilder(MESSAGES_BASE_QUERY_SQL);
    var params = new ArrayList<Object>();
    params.add(ftsQuery);
    params.add(personId);
    if (channelId != null) {
      params.add(channelId);
      sql.append(" AND t.channel_id = ?").append(params.size());
    }
    if (cursor != null) {
      var r = params.size() + 1;
      var a = r + 1;
      var tid = r + 2;
      var seq = r + 3;
      params.add(cursor.rankKey());
      params.add(cursor.atMillis());
      params.add(cursor.threadId());
      params.add(cursor.seq());
      sql.append(" AND (hits.rank_key > ?")
          .append(r)
          .append(" OR (hits.rank_key = ?")
          .append(r)
          .append(" AND (m.at < ?")
          .append(a)
          .append(" OR (m.at = ?")
          .append(a)
          .append(" AND (m.thread_id < ?")
          .append(tid)
          .append(" OR (m.thread_id = ?")
          .append(tid)
          .append(" AND m.seq < ?")
          .append(seq)
          .append("))))))");
    }
    params.add(limit);
    sql.append(" ORDER BY hits.rank_key ASC, m.at DESC, m.thread_id DESC, m.seq DESC LIMIT ?")
        .append(params.size());
    return db.query(
        sql.toString(),
        row -> {
          var threadId = row.text(0);
          var seq = row.integer(4);
          var authorId = row.text(5);
          var text = row.text(6);
          var atMillis = row.integer(7);
          var snippet = SearchQuery.snippet(text, tokens);
          String authorName;
          String authorKind;
          if (row.text(9) != null) {
            authorKind = "person";
            var display = row.text(10);
            authorName = Strings.isBlank(display) ? row.text(11) : display.strip();
          } else if (row.text(12) != null) {
            authorKind = "company_agent";
            var name = row.text(13);
            authorName = Strings.isBlank(name) ? row.text(14) : name.strip();
          } else {
            authorKind = "agent";
            authorName = Harnesses.displayName(authorId);
          }
          var hit =
              new MessageHit(
                  new MessageId(threadId, seq).format(),
                  threadId,
                  row.text(1),
                  row.text(2),
                  row.text(3),
                  seq,
                  authorId,
                  authorName,
                  authorKind,
                  text,
                  snippet,
                  SearchQuery.matchRanges(snippet, tokens),
                  Instant.ofEpochMilli(atMillis));
          return new RankedMessage(hit, row.integer(8), atMillis);
        },
        params.toArray());
  }

  private static List<RankedThread> queryThreads(
      Sqlite db,
      String ftsQuery,
      List<String> tokens,
      String personId,
      String channelId,
      SearchQuery.ThreadCursor cursor,
      int limit) {
    var sql =
        new StringBuilder(
            "WITH hits AS ("
                + " SELECT rowid AS fts_rowid,"
                + "        CAST(ROUND(bm25(threads_fts) * 1000000) AS INTEGER) AS rank_key"
                + " FROM threads_fts"
                + " WHERE threads_fts MATCH ?1"
                + ")"
                + " SELECT t.id, t.channel_id, c.name, t.title, t.activity, t.last_at,"
                + "        t.visibility, hits.rank_key"
                + " FROM hits"
                + " JOIN threads_fts_map fm ON fm.fts_rowid = hits.fts_rowid"
                + " JOIN threads t ON t.id = fm.thread_id"
                + " JOIN channels c ON c.id = t.channel_id AND c.archived_at IS NULL"
                + " JOIN channel_members cm"
                + "   ON cm.channel_id = t.channel_id AND cm.member_id = ?2 AND cm.left_at IS NULL"
                + " WHERE "
                + MessagingAccess.visible("?2"));
    var params = new ArrayList<Object>();
    params.add(ftsQuery);
    params.add(personId);
    if (channelId != null) {
      params.add(channelId);
      sql.append(" AND t.channel_id = ?").append(params.size());
    }
    if (cursor != null) {
      var r = params.size() + 1;
      var act = r + 1;
      var tid = r + 2;
      params.add(cursor.rankKey());
      params.add(cursor.activity());
      params.add(cursor.threadId());
      sql.append(" AND (hits.rank_key > ?")
          .append(r)
          .append(" OR (hits.rank_key = ?")
          .append(r)
          .append(" AND (t.activity < ?")
          .append(act)
          .append(" OR (t.activity = ?")
          .append(act)
          .append(" AND t.id < ?")
          .append(tid)
          .append("))))");
    }
    params.add(limit);
    sql.append(" ORDER BY hits.rank_key ASC, t.activity DESC, t.id DESC LIMIT ?")
        .append(params.size());
    return db.query(
        sql.toString(),
        row -> {
          var title = row.text(3);
          var snippet = SearchQuery.snippet(title, tokens);
          var hit =
              new ThreadHit(
                  row.text(0),
                  row.text(1),
                  row.text(2),
                  title,
                  snippet,
                  SearchQuery.matchRanges(snippet, tokens),
                  row.integer(4),
                  row.instant(5),
                  ThreadStore.Visibility.of(row.text(6)).orElseThrow());
          return new RankedThread(hit, row.integer(7));
        },
        params.toArray());
  }

  private static List<PersonHit> queryPeople(Sqlite db, String query, String channelId, int limit) {
    var escaped = SearchQuery.escapeLike(query.toLowerCase(Locale.ROOT));
    var contains = "%" + escaped + "%";
    var prefix = escaped + "%";
    if (channelId != null) {
      return db.query(
          "SELECT f.id, f.handle, COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)"
              + " FROM fdes f"
              + " JOIN channel_members cm"
              + "   ON cm.channel_id = ?1 AND cm.member_id = f.id AND cm.left_at IS NULL"
              + " WHERE f.status = 'active'"
              + "   AND (LOWER(f.handle) LIKE ?2 ESCAPE '\\'"
              + "        OR LOWER(COALESCE(f.display_name, '')) LIKE ?2 ESCAPE '\\')"
              + " ORDER BY CASE WHEN LOWER(f.handle) LIKE ?3 ESCAPE '\\' THEN 0 ELSE 1 END,"
              + "          f.handle ASC"
              + " LIMIT ?4",
          row -> new PersonHit(row.text(0), row.text(1), row.text(2)),
          channelId,
          contains,
          prefix,
          limit);
    }
    return db.query(
        "SELECT f.id, f.handle, COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)"
            + " FROM fdes f"
            + " WHERE f.status = 'active'"
            + "   AND (LOWER(f.handle) LIKE ?1 ESCAPE '\\'"
            + "        OR LOWER(COALESCE(f.display_name, '')) LIKE ?1 ESCAPE '\\')"
            + " ORDER BY CASE WHEN LOWER(f.handle) LIKE ?2 ESCAPE '\\' THEN 0 ELSE 1 END,"
            + "          f.handle ASC"
            + " LIMIT ?3",
        row -> new PersonHit(row.text(0), row.text(1), row.text(2)),
        contains,
        prefix,
        limit);
  }
}
