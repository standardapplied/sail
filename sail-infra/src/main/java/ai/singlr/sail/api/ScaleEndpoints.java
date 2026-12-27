/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.ActiveChannelThreads;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.SearchStore;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Handlers for K5 scale and search routes: {@code GET /v1/search} (K5g) and {@code POST
 * /v1/threads/{thread}/typing} (K5c).
 */
final class ScaleEndpoints {

  private static final long TYPING_TTL_SECONDS = 5L;

  private final MessagingRouter.Stores stores;

  ScaleEndpoints(MessagingRouter.Stores stores) {
    this.stores = stores;
  }

  static Positioned<ThreadStore.ThreadPage> channelThreads(
      MessagingRouter.Stores stores,
      ThreadStore threads,
      String personId,
      String channelId,
      Map<String, String> query) {
    var filter = query.get("filter");
    var before = MessagingRequest.before(query);
    var limit = MessagingRequest.limit(query);
    if (filter == null) {
      return threads.threads(personId, channelId, before, limit);
    }
    if ("active".equals(filter)) {
      return ActiveChannelThreads.activeThreads(
          stores.db(), stores.streamLog(), personId, channelId, before, limit);
    }
    var needsYou = false;
    var working = false;
    var tokens = filter.split(",", -1);
    for (var token : tokens) {
      switch (token) {
        case "needs_you" -> {
          if (needsYou) {
            throw new IllegalArgumentException(
                "Filter must be 'active' or a comma-separated subset of 'needs_you,working'.");
          }
          needsYou = true;
        }
        case "working" -> {
          if (working) {
            throw new IllegalArgumentException(
                "Filter must be 'active' or a comma-separated subset of 'needs_you,working'.");
          }
          working = true;
        }
        default ->
            throw new IllegalArgumentException(
                "Filter must be 'active' or a comma-separated subset of 'needs_you,working'.");
      }
    }
    return ActiveChannelThreads.filteredThreads(
        stores.db(),
        stores.streamLog(),
        personId,
        channelId,
        before,
        limit,
        false,
        needsYou,
        working);
  }

  /**
   * {@code GET /v1/threads?filter=active|unread&before=&limit=} (Q1): cross-channel active or
   * unread root threads visible to the caller, paged by {@code (activity DESC, id DESC)}.
   */
  ApiResponse allThreads(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("filter", "before", "limit"));
    var filter = query.get("filter");
    boolean includeNeedsYouAndWorking =
        switch (filter) {
          case "active" -> true;
          case "unread" -> false;
          case null, default ->
              throw new IllegalArgumentException("filter must be \"active\" or \"unread\".");
        };
    var positioned =
        ActiveChannelThreads.allThreads(
            stores.db(),
            stores.streamLog(),
            personId,
            includeNeedsYouAndWorking,
            MessagingRequest.before(query),
            MessagingRequest.limit(query));
    var response = MessagingViews.threads(positioned);
    ThreadQueueEndpoints.enrichThreadList(stores, personId, positioned.value().threads(), response);
    return response;
  }

  ApiResponse search(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(
        query, Set.of("q", "scope", "channel_id", "limit", "before"));
    var scope = SearchStore.Scope.parse(query.get("scope"));
    var rawLimit = query.get("limit");
    Integer limit = null;
    if (rawLimit != null) {
      try {
        limit = Integer.parseInt(rawLimit);
      } catch (NumberFormatException invalid) {
        throw new IllegalArgumentException("limit must be a positive integer.", invalid);
      }
    }
    var found =
        SearchStore.search(
            stores.db(),
            stores.streamLog(),
            personId,
            query.get("q"),
            scope,
            query.get("channel_id"),
            limit,
            MessagingRequest.before(query));
    return searchView(found, scope);
  }

  ApiResponse typing(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    var threadId = params.get("thread");
    var expiresAt = stores.clock().instant().plusSeconds(TYPING_TTL_SECONDS);
    var frame = StreamConnection.Delivery.typing(threadId, personId, expiresAt);
    stores
        .streamLog()
        .whoReadsAsMember(
            personId,
            threadId,
            stores.hub().isFocused(threadId)
                ? audience -> stores.hub().typing(audience, personId, frame)
                : null);
    return ApiResponse.noContent();
  }

  private static ApiResponse searchView(
      Positioned<SearchStore.Result> positioned, SearchStore.Scope scope) {
    var result = positioned.value();
    var includeKnowledge =
        scope == SearchStore.Scope.KNOWLEDGE
            || !result.knowledge().isEmpty()
            || result.more().knowledge();
    var body = new LinkedHashMap<String, Object>();
    body.put("query", result.query());
    body.put("messages", result.messages().stream().map(ScaleEndpoints::searchMessage).toList());
    body.put("threads", result.threads().stream().map(ScaleEndpoints::searchThread).toList());
    body.put("people", result.people().stream().map(ScaleEndpoints::searchPerson).toList());
    body.put("artifacts", result.artifacts().stream().map(ScaleEndpoints::searchArtifact).toList());
    if (includeKnowledge) {
      body.put(
          "knowledge", result.knowledge().stream().map(ScaleEndpoints::searchKnowledge).toList());
    }
    body.put("more", searchMore(result.more(), includeKnowledge));
    result.next().ifPresent(next -> body.put("next", next));
    return MessagingViews.positioned(body, positioned.seq());
  }

  private static Map<String, Object> searchMessage(SearchStore.MessageHit hit) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", hit.id());
    map.put("thread_id", hit.threadId());
    map.put("channel_id", hit.channelId());
    map.put("channel_name", hit.channelName());
    map.put("thread_title", hit.threadTitle());
    map.put("seq", hit.seq());
    map.put("author", hit.authorId());
    map.put("author_name", hit.authorName());
    map.put("author_kind", hit.authorKind());
    map.put("text", hit.text());
    map.put("snippet", hit.snippet());
    putMatches(map, hit.matches());
    map.put("at", DateTimeUtils.format(hit.at()));
    return map;
  }

  private static Map<String, Object> searchThread(SearchStore.ThreadHit hit) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", hit.id());
    map.put("channel_id", hit.channelId());
    map.put("channel_name", hit.channelName());
    map.put("title", hit.title());
    map.put("snippet", hit.snippet());
    putMatches(map, hit.matches());
    map.put("activity", hit.activity());
    map.put("last_at", DateTimeUtils.format(hit.lastAt()));
    map.put("visibility", hit.visibility().wire());
    return map;
  }

  private static Map<String, Object> searchPerson(SearchStore.PersonHit hit) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", hit.id());
    map.put("handle", hit.handle());
    map.put("name", hit.name());
    return map;
  }

  private static Map<String, Object> searchArtifact(SearchStore.ArtifactHit hit) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", hit.id());
    map.put("title", hit.title());
    map.put("kind", hit.kind().wire());
    map.put("mime_type", hit.mimeType());
    map.put("filename", hit.filename());
    map.put("content_hash", hit.contentHash());
    map.put("size_bytes", hit.sizeBytes());
    map.put("scope", hit.scope().wire());
    if (hit.channelId() != null) {
      map.put("channel_id", hit.channelId());
    }
    if (hit.channelName() != null) {
      map.put("channel_name", hit.channelName());
    }
    if (hit.threadId() != null) {
      map.put("thread_id", hit.threadId());
    }
    map.put("owner_id", hit.ownerId());
    map.put("created_by", hit.createdBy());
    if (hit.workspacePath() != null) {
      map.put("workspace_path", hit.workspacePath());
    }
    if (hit.sourceUrl() != null) {
      map.put("source_url", hit.sourceUrl());
    }
    map.put("content_url", "/v1/artifacts/" + hit.id() + "/content");
    map.put("snippet", hit.snippet());
    putMatches(map, hit.matches());
    map.put("created_at", DateTimeUtils.format(hit.createdAt()));
    map.put("updated_at", DateTimeUtils.format(hit.updatedAt()));
    return map;
  }

  private static Map<String, Object> searchKnowledge(SearchStore.KnowledgeHit hit) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", hit.id());
    map.put("scope", hit.scope().wire());
    if (hit.channelId() != null) {
      map.put("channel_id", hit.channelId());
    }
    if (hit.channelName() != null) {
      map.put("channel_name", hit.channelName());
    }
    if (hit.ownerId() != null) {
      map.put("owner_id", hit.ownerId());
    }
    map.put("path", hit.path());
    map.put("size_bytes", hit.sizeBytes());
    map.put("line_count", hit.lineCount());
    map.put("revision", hit.revision());
    map.put("protected", hit.isProtected());
    map.put("updated_by", hit.updatedBy());
    if (!Strings.isBlank(hit.updatedByName())) {
      map.put("updated_by_name", hit.updatedByName());
    }
    map.put("updated_at", DateTimeUtils.format(hit.updatedAt()));
    map.put("snippet", hit.snippet());
    putMatches(map, hit.matches());
    return map;
  }

  private static Map<String, Object> searchMore(SearchStore.More more, boolean includeKnowledge) {
    var map = new LinkedHashMap<String, Object>();
    map.put("messages", more.messages());
    map.put("threads", more.threads());
    map.put("people", more.people());
    map.put("artifacts", more.artifacts());
    if (includeKnowledge) {
      map.put("knowledge", more.knowledge());
    }
    return map;
  }

  private static void putMatches(Map<String, Object> map, List<SearchStore.MatchRange> matches) {
    if (!matches.isEmpty()) {
      map.put(
          "matches",
          matches.stream()
              .map(
                  range -> {
                    var entry = new LinkedHashMap<String, Object>();
                    entry.put("start", range.start());
                    entry.put("length", range.length());
                    return entry;
                  })
              .toList());
    }
  }
}
