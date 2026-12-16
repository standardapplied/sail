/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Set;

/**
 * Channel menu and person-level thread-done endpoints: channel notification preferences, pinning,
 * archiving, leaving, and thread done/reopen.
 */
final class ChannelMenuEndpoints {

  private static final Set<String> CHANNEL_NOTIFICATIONS_FIELDS = Set.of("level");
  private static final Set<String> CHANNEL_PIN_FIELDS = Set.of("pinned");
  private static final String INVALID_NOTIFICATIONS =
      "level must be \"all\", \"needs_you\" or \"none\".";

  private final ChannelStore channels;
  private final ThreadStore threads;
  private final MessagingRouter.Turns turns;

  ChannelMenuEndpoints(ChannelStore channels, ThreadStore threads, MessagingRouter.Turns turns) {
    this.channels = channels;
    this.threads = threads;
    this.turns = turns;
  }

  ApiResponse setChannelNotifications(
      String personId, HttpExchange exchange, Map<String, String> params) throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var level = parseNotifications(JsonBody.readMap(exchange));
    var updated = channels.setNotifications(personId, params.get("channel"), level);
    return MessagingViews.positioned(
        MessagingObjects.channelObject(updated.value()), updated.seq());
  }

  ApiResponse setChannelPin(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var pinned = parsePin(JsonBody.readMap(exchange));
    var updated = channels.setPinned(personId, params.get("channel"), pinned);
    return MessagingViews.positioned(
        MessagingObjects.channelObject(updated.value()), updated.seq());
  }

  ApiResponse archiveChannel(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    var archivedAt = channels.archiveChannel(personId, params.get("channel"));
    turns.settle();
    return MessagingViews.memberRemoved(archivedAt);
  }

  ApiResponse leaveChannel(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    var leftAt = channels.removeMember(personId, params.get("channel"), personId);
    turns.settle();
    return MessagingViews.memberRemoved(leftAt);
  }

  ApiResponse doneThread(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    return MessagingViews.thread(threads.doneThread(personId, params.get("thread")));
  }

  ApiResponse reopenThread(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    return MessagingViews.thread(threads.reopenThread(personId, params.get("thread")));
  }

  private static ChannelStore.Notifications parseNotifications(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CHANNEL_NOTIFICATIONS_FIELDS);
    var raw = body.get("level");
    if (!(raw instanceof String word)) {
      throw new IllegalArgumentException(INVALID_NOTIFICATIONS);
    }
    return ChannelStore.Notifications.of(word)
        .orElseThrow(() -> new IllegalArgumentException(INVALID_NOTIFICATIONS));
  }

  private static boolean parsePin(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CHANNEL_PIN_FIELDS);
    var raw = body.get("pinned");
    if (!(raw instanceof Boolean pinned)) {
      throw new IllegalArgumentException("pinned must be true or false.");
    }
    return pinned;
  }
}
