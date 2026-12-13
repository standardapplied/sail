/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * HTTP handlers for a thread's computer, its owner's alone: which workspace it is, its start, and
 * the terminal and files tickets into it; invoked through {@link MessagingEndpoints#invoke} so
 * every route shares the single person resolution and refusal ladder.
 */
final class ComputerEndpoints {

  private final MessagingRouter.Turns turns;
  private final ThreadComputers computers;

  ComputerEndpoints(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      Optional<TerminalTickets> terminal) {
    this.turns = Objects.requireNonNull(turns, "turns");
    this.computers = new ThreadComputers(stores.computers(), stores.fdes(), terminal, turns);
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
    return MessagingViews.ticket(
        computers.terminal(
            personId,
            ApiAuth.credentialOf(exchange),
            params.get("thread"),
            asked.session(),
            asked.open()));
  }

  /**
   * {@code POST /v1/threads/{t}/files:ticket}: a files ticket to the thread's running computer, its
   * owner's; no body and no query.
   */
  ApiResponse filesTicket(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    return MessagingViews.ticket(
        computers.files(personId, ApiAuth.credentialOf(exchange), params.get("thread")));
  }
}
