/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ChannelCandidates;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingMentionException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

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

  private final FdeStore fdes;
  private final ChannelStore channels;
  private final ChannelCandidates candidates;
  private final ThreadStore threads;
  private final ThreadMessages messages;
  private final ThreadAgents agents;
  private final MessagingRouter.Turns turns;
  private final ThreadComputers computers;

  MessagingEndpoints(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      Optional<TerminalTickets> terminal) {
    Objects.requireNonNull(stores, "stores");
    this.computers =
        new ThreadComputers(
            stores.computers(), stores.fdes(), terminal, Objects.requireNonNull(turns, "turns"));
    this.fdes = stores.fdes();
    this.channels = stores.channels();
    this.candidates = stores.candidates();
    this.threads = stores.threads();
    this.messages = stores.messages();
    this.agents = stores.agents();
    this.turns = Objects.requireNonNull(turns, "turns");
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
    var positioned = threads.thread(personId, params.get("thread"));
    return MessagingViews.thread(positioned, turns.turnOf(positioned.value()));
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
    var started =
        channels.flagged(
            personId,
            () ->
                threads.createThread(
                    personId,
                    params.get("channel"),
                    body.clientId(),
                    body.title(),
                    body.text(),
                    body.visibility(),
                    body.mentions()),
            made -> made.value().id());
    var result = started.answer();
    if (result.value().agent() != null) {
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

  /**
   * {@code GET /v1/threads/{t}/computer}: which workspace the thread's computer is, its owner's.
   */
  ApiResponse computer(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    return MessagingViews.computer(computers.computer(personId, params.get("thread")));
  }

  /**
   * {@code POST /v1/threads/{t}/computer:start}: the thread's computer begun for its owner, made
   * off the request; {@code 202} when it begins, {@code 200} when it is starting or running
   * already.
   */
  ApiResponse startComputer(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    var threadId = params.get("thread");
    return MessagingViews.computerStarted(threadId, turns.startComputer(personId, threadId));
  }

  /**
   * {@code POST /v1/threads/{t}/terminal:ticket}: a ticket to the thread's terminal, its owner's.
   */
  ApiResponse terminalTicket(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var asked = MessagingRequest.terminalTicket(JsonBody.readMap(exchange));
    return MessagingViews.terminalTicket(
        computers.terminal(
            personId,
            ApiAuth.credentialOf(exchange),
            params.get("thread"),
            asked.session(),
            asked.open()));
  }

  ApiResponse steps(String personId, HttpExchange exchange, Map<String, String> params) {
    var after = MessagingRequest.after(ApiExchange.query(exchange.getRequestURI()));
    return MessagingViews.steps(
        turns.steps(personId, params.get("thread"), params.get("message"), after));
  }

  ApiResponse messages(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    return MessagingViews.messages(
        messages.messages(
            personId,
            params.get("thread"),
            MessagingRequest.beforeSeq(query),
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
                    body.mentions()),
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
