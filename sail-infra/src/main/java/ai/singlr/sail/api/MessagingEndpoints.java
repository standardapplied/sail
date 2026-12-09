/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingMentionException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;

/**
 * Resolves the calling person, translates store exceptions into HTTP refusals and runs each
 * messaging endpoint against {@link ChannelStore} and {@link ThreadStore}.
 */
final class MessagingEndpoints {

  @FunctionalInterface
  interface Endpoint {
    ApiResponse run(String personId, HttpExchange exchange, Map<String, String> params)
        throws IOException;
  }

  private final FdeStore fdes;
  private final ChannelStore channels;
  private final ThreadStore threads;

  MessagingEndpoints(MessagingRouter.Stores stores) {
    Objects.requireNonNull(stores, "stores");
    this.fdes = stores.fdes();
    this.channels = stores.channels();
    this.threads = stores.threads();
  }

  ApiResponse invoke(Endpoint endpoint, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var personId = personId(fdes);
    try {
      return endpoint.run(personId, exchange, params);
    } catch (MessagingNotFoundException e) {
      throw new ApiException(ErrorCode.NOT_FOUND, e.getMessage());
    } catch (MessagingRefusedException e) {
      throw new ApiException(ErrorCode.FORBIDDEN, e.getMessage());
    } catch (MessagingConflictException e) {
      throw new ApiException(ErrorCode.CONFLICT, e.getMessage());
    } catch (MessagingMentionException e) {
      throw ApiException.field(
          ErrorCode.INVALID_REQUEST, e.getMessage(), "mentions", e.why().wire(), e);
    }
  }

  ApiResponse me(String personId, HttpExchange exchange, Map<String, String> params) {
    return MessagingViews.me(channels.me(personId));
  }

  ApiResponse createChannel(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.createChannel(JsonBody.readMap(exchange));
    return MessagingViews.channel(channels.createChannel(personId, body.clientId(), body.name()));
  }

  ApiResponse readChannel(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    return MessagingViews.channel(channels.readChannel(personId, params.get("channel")));
  }

  ApiResponse members(String personId, HttpExchange exchange, Map<String, String> params) {
    return MessagingViews.members(channels.members(personId, params.get("channel")));
  }

  ApiResponse addMember(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.memberId(JsonBody.readMap(exchange));
    return MessagingViews.member(channels.addMember(personId, params.get("channel"), body.id()));
  }

  ApiResponse removeMember(String personId, HttpExchange exchange, Map<String, String> params) {
    return MessagingViews.memberRemoved(
        channels.removeMember(personId, params.get("channel"), params.get("id")));
  }

  ApiResponse thread(String personId, HttpExchange exchange, Map<String, String> params) {
    return MessagingViews.thread(threads.thread(personId, params.get("thread")));
  }

  ApiResponse threads(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    return MessagingViews.threads(
        threads.threads(
            personId,
            params.get("channel"),
            MessagingRequest.before(query),
            MessagingRequest.limit(query)));
  }

  ApiResponse createThread(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.createThread(JsonBody.readMap(exchange));
    return MessagingViews.thread(
        threads.createThread(
            personId,
            params.get("channel"),
            body.clientId(),
            body.title(),
            body.text(),
            body.visibility(),
            body.mentions()));
  }

  ApiResponse addParticipant(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.memberId(JsonBody.readMap(exchange));
    return MessagingViews.thread(threads.addParticipant(personId, params.get("thread"), body.id()));
  }

  ApiResponse removeParticipant(
      String personId, HttpExchange exchange, Map<String, String> params) {
    return MessagingViews.thread(
        threads.removeParticipant(personId, params.get("thread"), params.get("id")));
  }

  ApiResponse addAgent(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.memberId(JsonBody.readMap(exchange));
    return MessagingViews.thread(threads.addAgent(personId, params.get("thread"), body.id()));
  }

  ApiResponse removeAgent(String personId, HttpExchange exchange, Map<String, String> params) {
    return MessagingViews.thread(
        threads.removeAgent(personId, params.get("thread"), params.get("id")));
  }

  ApiResponse setDirect(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var direct = MessagingRequest.direct(JsonBody.readMap(exchange));
    return MessagingViews.thread(threads.setDirect(personId, params.get("thread"), direct));
  }

  ApiResponse readThread(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.readThread(JsonBody.readMap(exchange));
    return MessagingViews.threadRead(
        channels.readThread(personId, params.get("thread"), body.seq()));
  }

  ApiResponse messages(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    return MessagingViews.messages(
        threads.messages(
            personId,
            params.get("thread"),
            MessagingRequest.beforeSeq(query),
            MessagingRequest.limit(query)));
  }

  ApiResponse postMessage(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.postMessage(JsonBody.readMap(exchange));
    return MessagingViews.message(
        threads.postMessage(
            personId,
            params.get("thread"),
            body.clientId(),
            body.text(),
            body.when(),
            body.mentions()));
  }

  static String personId(FdeStore fdes) {
    return Access.attendee(Actor.current())
        .flatMap(fdes::byHandle)
        .map(FdeStore.Fde::id)
        .orElseThrow(
            () ->
                new ApiException(
                    ErrorCode.FORBIDDEN,
                    "This credential acts for no person.",
                    "Use a credential bound to a person."));
  }
}
