/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineSeeder;
import ai.singlr.sail.store.ChannelCandidates;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingMentionException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadCreation;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadQueue;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.function.ToLongFunction;

/**
 * Resolves the calling person, translates store exceptions into HTTP refusals and runs each
 * messaging endpoint against {@link ChannelStore}, {@link ThreadStore}, {@link ThreadMessages} and
 * {@link ThreadAgents}.
 */
final class MessagingEndpoints {

  @FunctionalInterface
  interface Endpoint {
    ApiResponse run(String personId, HttpExchange exchange, Map<String, String> params)
        throws IOException;
  }

  private final MessagingRouter.Stores stores;
  private final FdeStore fdes;
  private final ChannelStore channels;
  private final ChannelCandidates candidates;
  private final ThreadStore threads;
  private final ThreadMessages messages;
  private final ThreadAgents agents;
  private final MessagingRouter.Turns turns;
  private final ToLongFunction<String> terminalAttentionCount;

  MessagingEndpoints(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      ToLongFunction<String> terminalAttentionCount) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.fdes = stores.fdes();
    this.channels = stores.channels();
    this.candidates = stores.candidates();
    this.threads = stores.threads();
    this.messages = stores.messages();
    this.agents = stores.agents();
    this.turns = Objects.requireNonNull(turns, "turns");
    this.terminalAttentionCount =
        Objects.requireNonNull(terminalAttentionCount, "terminalAttentionCount");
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
    var positioned = channels.me(personId, stores.clock().instant().toEpochMilli());
    var terminalsAttention = Math.max(0L, terminalAttentionCount.applyAsLong(personId));
    return MessagingViews.me(positioned, terminalsAttention);
  }

  ApiResponse createChannel(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.createChannel(JsonBody.readMap(exchange));
    var created =
        channels.createChannel(personId, body.clientId(), body.name(), body.defaultAgent());
    var seeded =
        RoutineSeeder.seedIfAbsent(
            stores.db(),
            created.value().id(),
            personId,
            created.value().defaultAgent(),
            stores.clock().instant());
    return MessagingViews.channel(
        seeded
            ? new Created<>(created.value(), created.created(), stores.streamLog().position())
            : created);
  }

  ApiResponse updateChannel(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.updateChannel(JsonBody.readMap(exchange));
    var updated =
        channels.updateChannel(
            personId,
            params.get("channel"),
            body.name(),
            body.hasDefaultAgent(),
            body.defaultAgent(),
            body.agentsPaused());
    return MessagingViews.positioned(
        MessagingObjects.channelObject(updated.value()), updated.seq());
  }

  ApiResponse readChannel(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.readChannel(JsonBody.readMap(exchange));
    return MessagingViews.channelRead(
        channels.readChannel(personId, params.get("channel"), body.upTo()));
  }

  ApiResponse members(String personId, HttpExchange exchange, Map<String, String> params) {
    return MessagingViews.members(channels.members(personId, params.get("channel")));
  }

  /**
   * {@code GET /v1/channels/{c}/candidates}: whom the caller can add, of the roster as they may
   * read it. Its gate is the add's, so who reads it is who adds.
   */
  ApiResponse candidates(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    return MessagingViews.candidates(
        candidates.of(personId, params.get("channel"), Access.audience(Actor.current())));
  }

  ApiResponse addMember(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.memberId(JsonBody.readMap(exchange));
    return MessagingViews.member(channels.addMember(personId, params.get("channel"), body.id()));
  }

  ApiResponse removeMember(String personId, HttpExchange exchange, Map<String, String> params) {
    var removedAt = channels.removeMember(personId, params.get("channel"), params.get("id"));
    turns.settle();
    return MessagingViews.memberRemoved(removedAt);
  }

  ApiResponse thread(String personId, HttpExchange exchange, Map<String, String> params) {
    var positioned = threads.threadDetail(personId, params.get("thread"));
    var thread = positioned.value().thread();
    var id = thread.id();
    var body = MessagingObjects.threadDetailObject(positioned.value());
    var threadQueue = new ThreadQueue(stores.db(), stores.streamLog());
    MessagingObjects.withChildCounts(body, threadQueue.childStats(personId, List.of(id)).get(id));
    if (thread.turnOpen() && !thread.agents().isEmpty()) {
      MessagingObjects.withQueue(body, threadQueue.forThread(id));
    }
    return MessagingViews.threadDetail(body, turns.turnOf(thread), positioned.seq());
  }

  ApiResponse threads(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("before", "limit", "filter"));
    var positioned =
        ScaleEndpoints.channelThreads(stores, threads, personId, params.get("channel"), query);
    var response = MessagingViews.threads(positioned);
    ThreadQueueEndpoints.enrichThreadList(stores, personId, positioned.value().threads(), response);
    return response;
  }

  ApiResponse children(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("before", "limit"));
    var positioned =
        threads.childrenPage(
            personId,
            params.get("thread"),
            MessagingRequest.before(query),
            MessagingRequest.limit(query));
    var response = MessagingViews.threads(positioned);
    ThreadQueueEndpoints.enrichChildList(stores, personId, positioned.value().threads(), response);
    return response;
  }

  ApiResponse setCloak(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, Set.of("cloak_override"));
    if (!body.containsKey("cloak_override")) {
      throw new IllegalArgumentException("cloak_override is required.");
    }
    var raw = body.get("cloak_override");
    if (raw != null && !(raw instanceof Boolean)) {
      throw new IllegalArgumentException("cloak_override must be true, false or null.");
    }
    return MessagingViews.thread(
        threads.setCloakOverride(personId, params.get("thread"), (Boolean) raw));
  }

  ApiResponse createThread(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.createThread(JsonBody.readMap(exchange));
    turns.computers().requireUsableRunner(personId, body.runnerId());
    var started =
        channels.flagged(
            personId,
            () ->
                ThreadCreation.createThread(
                    threads,
                    personId,
                    params.get("channel"),
                    body.clientId(),
                    body.title(),
                    body.text(),
                    body.visibility(),
                    body.mentions(),
                    body.agent(),
                    body.crossChannelScope(),
                    body.refs()),
            made -> made.value().id());
    var result = started.answer();
    turns
        .computers()
        .startRequestedIfCreated(personId, result.value().id(), body.runnerId(), result.created());
    if (!result.value().agents().isEmpty()) {
      turns.posted(result.value().id(), personId, false);
    }
    return MessagingViews.thread(started);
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
    return MessagingViews.thread(agents.addAgent(personId, params.get("thread"), body.id()));
  }

  ApiResponse removeAgent(String personId, HttpExchange exchange, Map<String, String> params) {
    var updated = agents.removeAgent(personId, params.get("thread"), params.get("id"));
    turns.settle();
    return MessagingViews.thread(updated);
  }

  ApiResponse setDirect(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var direct = MessagingRequest.direct(JsonBody.readMap(exchange));
    return MessagingViews.thread(agents.setDirect(personId, params.get("thread"), direct));
  }

  ApiResponse readThread(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.readThread(JsonBody.readMap(exchange));
    return MessagingViews.threadRead(
        channels.readThread(personId, params.get("thread"), body.seq()));
  }

  ApiResponse interrupt(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    return MessagingViews.thread(turns.interrupt(personId, params.get("thread")));
  }

  ApiResponse steps(String personId, HttpExchange exchange, Map<String, String> params) {
    var after = MessagingRequest.after(ApiExchange.query(exchange.getRequestURI()));
    return MessagingViews.steps(
        turns.steps(personId, params.get("thread"), params.get("message"), after));
  }

  ApiResponse messages(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(
        query, Set.of("before_seq", "after_seq", "around_seq", "limit"));
    return MessagingViews.messages(
        messages.messages(
            personId,
            params.get("thread"),
            MessagingRequest.beforeSeq(query),
            ThreadQueueEndpoints.optionalSeq(query, "after_seq"),
            ThreadQueueEndpoints.optionalSeq(query, "around_seq"),
            MessagingRequest.limit(query)));
  }

  ApiResponse postMessage(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var body = MessagingRequest.postMessage(JsonBody.readMap(exchange));
    var posted =
        channels.flagged(
            personId,
            () ->
                messages.postMessage(
                    personId,
                    params.get("thread"),
                    body.clientId(),
                    body.text(),
                    body.when(),
                    body.mentions(),
                    body.refs()),
            made -> made.value().threadId());
    var result = posted.answer();
    turns.posted(
        result.value().threadId(),
        personId,
        result.created() && body.when() == ThreadMessages.ReplyWhen.NOW);
    return MessagingViews.message(posted);
  }

  ApiResponse answerAsk(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = MessagingRequest.answerAsk(JsonBody.readMap(exchange));
    return MessagingViews.message(
        turns.answer(
            personId, params.get("thread"), params.get("message"), body.clientId(), body.reply()));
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
