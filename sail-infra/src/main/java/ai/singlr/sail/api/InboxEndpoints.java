/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.InboxStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP handlers for the caller's inbox, invoked through {@link MessagingEndpoints#invoke} so every
 * route shares the single person resolution and refusal ladder: an inbox is only ever its caller's.
 */
final class InboxEndpoints {

  private static final Set<String> PAGE_QUERY = Set.of("before", "limit", "state");

  private final InboxStore inbox;

  InboxEndpoints(InboxStore inbox) {
    this.inbox = Objects.requireNonNull(inbox, "inbox");
  }

  ApiResponse page(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, PAGE_QUERY);
    return InboxViews.page(
        inbox.page(
            personId, state(query), MessagingRequest.before(query), MessagingRequest.limit(query)));
  }

  private static InboxStore.Filter state(Map<String, String> query) {
    if (!query.containsKey("state")) {
      return InboxStore.Filter.ACTIVE;
    }
    return switch (query.get("state")) {
      case "active" -> InboxStore.Filter.ACTIVE;
      case "done" -> InboxStore.Filter.DONE;
      default -> throw new IllegalArgumentException("state must be \"active\" or \"done\".");
    };
  }

  ApiResponse snooze(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var until = MessagingRequest.snooze(JsonBody.readMap(exchange));
    return InboxViews.item(inbox.snooze(personId, params.get("item"), until));
  }

  ApiResponse done(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    return InboxViews.item(inbox.done(personId, params.get("item")));
  }

  ApiResponse reopen(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    return InboxViews.item(inbox.reopen(personId, params.get("item")));
  }
}
