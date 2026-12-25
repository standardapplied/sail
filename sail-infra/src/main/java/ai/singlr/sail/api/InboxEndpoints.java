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

  private static final Set<String> PAGE_QUERY = Set.of("before", "limit", "state", "kind");

  private final InboxStore inbox;

  InboxEndpoints(InboxStore inbox) {
    this.inbox = Objects.requireNonNull(inbox, "inbox");
  }

  ApiResponse page(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, PAGE_QUERY);
    return InboxViews.page(
        inbox.page(
            personId,
            filter(query),
            MessagingRequest.before(query),
            MessagingRequest.limit(query)));
  }

  private static InboxStore.Filter filter(Map<String, String> query) {
    var rawState = query.get("state");
    var rawKind = query.get("kind");
    if (rawKind != null && !"needs_you".equals(rawKind)) {
      throw new IllegalArgumentException("kind must be \"needs_you\".");
    }
    InboxStore.Filter state;
    if (rawState == null || "active".equals(rawState)) {
      state = InboxStore.Filter.ACTIVE;
    } else if ("done".equals(rawState)) {
      state = InboxStore.Filter.DONE;
    } else {
      throw new IllegalArgumentException("state must be \"active\" or \"done\".");
    }
    if ("needs_you".equals(rawKind)) {
      if (state == InboxStore.Filter.DONE) {
        throw new IllegalArgumentException("kind=needs_you only applies to open inbox items.");
      }
      return InboxStore.Filter.NEEDS_YOU;
    }
    return state;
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
