/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadQueue;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** HTTP handlers for {@code /v1/threads/{thread}/queue/{agent}*} and thread-list enrichment. */
final class ThreadQueueEndpoints {

  private static final Set<String> CLIENT_ID_FIELDS = Set.of("client_id");

  private final ThreadAgents agents;
  private final ThreadQueue queue;
  private final MessagingRouter.Turns turns;

  ThreadQueueEndpoints(MessagingRouter.Stores stores, MessagingRouter.Turns turns) {
    this.agents = stores.agents();
    this.queue = new ThreadQueue(stores.db(), stores.streamLog());
    this.turns = turns;
  }

  ApiResponse setCrossChannelScope(
      String personId, HttpExchange exchange, Map<String, String> params) throws IOException {
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, Set.of("cross_channel_scope"));
    if (!(body.get("cross_channel_scope") instanceof Boolean enabled)) {
      throw new IllegalArgumentException("cross_channel_scope must be true or false.");
    }
    return MessagingViews.thread(
        agents.setCrossChannelScope(personId, params.get("thread"), enabled));
  }

  ApiResponse runNow(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, CLIENT_ID_FIELDS);
    var clientId = requireClientIdField(body);
    var threadId = params.get("thread");
    var agent = params.get("agent");
    var result = queue.runNow(personId, threadId, agent, clientId);
    if (!result.replayed()) {
      turns.posted(threadId, personId, result.interruptOpenTurn());
    }
    return enrichedThreadResponse(personId, result.thread());
  }

  ApiResponse removeQueued(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, CLIENT_ID_FIELDS);
    var clientId = query.get("client_id");
    if (clientId == null) {
      var body = JsonBody.readMap(exchange);
      MessagingRequest.rejectUnknown(body, CLIENT_ID_FIELDS);
      clientId = requireClientIdField(body);
    } else {
      MessagingLimits.requireClientId(clientId);
    }
    var updated = queue.removeQueued(personId, params.get("thread"), params.get("agent"), clientId);
    return enrichedThreadResponse(personId, updated);
  }

  private ApiResponse enrichedThreadResponse(
      String personId, Positioned<ThreadStore.Thread> positioned) {
    var id = positioned.value().id();
    var map = MessagingObjects.threadObject(positioned.value(), true);
    MessagingObjects.withChildCounts(map, queue.childStats(personId, List.of(id)).get(id));
    MessagingObjects.withQueue(map, queue.forThread(id));
    return MessagingViews.positioned(map, positioned.seq());
  }

  static void enrichThreadList(
      MessagingRouter.Stores stores,
      String personId,
      List<ThreadStore.Thread> list,
      ApiResponse response) {
    enrichThreads(stores, personId, list, response, false);
  }

  static void enrichChildList(
      MessagingRouter.Stores stores,
      String personId,
      List<ThreadStore.Thread> list,
      ApiResponse response) {
    enrichThreads(stores, personId, list, response, true);
  }

  private static void enrichThreads(
      MessagingRouter.Stores stores,
      String personId,
      List<ThreadStore.Thread> list,
      ApiResponse response,
      boolean includeLatestArtifact) {
    if (list.isEmpty()) {
      return;
    }
    var ids = list.stream().map(ThreadStore.Thread::id).toList();
    var openIds =
        list.stream()
            .filter(t -> t.turnOpen() && !t.agents().isEmpty())
            .map(ThreadStore.Thread::id)
            .toList();
    var threadQueue = new ThreadQueue(stores.db(), stores.streamLog());
    var stats = threadQueue.childStats(personId, ids);
    var queues =
        openIds.isEmpty()
            ? Map.<String, List<ThreadQueue.Entry>>of()
            : threadQueue.forThreads(openIds);
    var artifacts =
        includeLatestArtifact
            ? threadQueue.latestArtifacts(personId, ids)
            : Map.<String, String>of();
    if (stats.isEmpty() && queues.isEmpty() && artifacts.isEmpty()) {
      return;
    }
    @SuppressWarnings("unchecked")
    var items = (List<Map<String, Object>>) response.body().get("threads");
    for (var item : items) {
      var id = (String) item.get("id");
      MessagingObjects.withChildCounts(item, stats.get(id));
      MessagingObjects.withQueue(item, queues.get(id));
      if (includeLatestArtifact) {
        MessagingObjects.withLatestArtifact(item, artifacts.get(id));
      }
    }
  }

  static Long optionalSeq(Map<String, String> query, String name) {
    var raw = query.get(name);
    if (raw == null) {
      return null;
    }
    try {
      return MessagingLimits.requirePositiveSeq(Long.parseLong(raw), name);
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException(name + " must be a positive integer.", e);
    }
  }

  private static String requireClientIdField(Map<String, Object> body) {
    var raw = body.get("client_id");
    if (!(raw instanceof String text)) {
      throw new IllegalArgumentException("client_id is required.");
    }
    return MessagingLimits.requireClientId(text);
  }
}
