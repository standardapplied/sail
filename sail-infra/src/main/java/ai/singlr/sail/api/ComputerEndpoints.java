/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.store.ActiveChannelThreads;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * HTTP handlers for a thread's computer, its owner's alone: which workspace it is, its start, stop
 * and delete with the look at what it holds first, and the terminal and files tickets into it;
 * invoked through {@link MessagingEndpoints#invoke} so every route shares the single person
 * resolution and refusal ladder.
 */
final class ComputerEndpoints {

  private final MessagingRouter.Turns turns;
  private final ThreadStore threads;
  private final ThreadComputers computers;
  private final SignInTicketEndpoint signIn;

  ComputerEndpoints(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      Optional<TerminalTickets> terminal,
      Optional<RemoteTerminalRelay> remoteTerminal) {
    this.turns = Objects.requireNonNull(turns, "turns");
    this.threads = stores.threads();
    var titles = new TerminalSessionTitleStore(stores.db(), stores.streamLog(), stores.clock());
    this.computers =
        new ThreadComputers(
            stores.computers(),
            titles,
            stores.fdes(),
            terminal,
            new RemoteThreadTerminals(stores.runners(), remoteTerminal, titles, turns),
            turns);
    this.signIn = new SignInTicketEndpoint(stores, turns, computers, terminal, remoteTerminal);
  }

  ThreadComputers computers() {
    return computers;
  }

  /**
   * {@code GET /v1/running}: caller's own threads with a starting or running computer, plus visible
   * threads whose agent turn is open, optionally cursor-paged via {@code before} and {@code limit}
   * (K5f).
   */
  ApiResponse running(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("before", "limit", "filter"));
    var before = MessagingRequest.before(query);
    var limit = MessagingRequest.limit(query);
    var filter = query.get("filter");
    var page =
        switch (filter) {
          case null -> ActiveChannelThreads.runningPage(threads, personId, before, limit);
          case "turns" -> ActiveChannelThreads.runningTurnsPage(threads, personId, before, limit);
          default -> throw new IllegalArgumentException("filter must be \"turns\".");
        };
    return MessagingViews.threads(page);
  }

  /**
   * {@code GET /v1/terminals}: caller's own present thread sandboxes ({@code running}, {@code
   * starting}, {@code failed}, and {@code stopped}, excluding done non-kept stopped sandboxes) with
   * their thread state and live terminal sessions.
   */
  ApiResponse terminals(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var listed =
        computers.terminals(
            personId,
            ApiAuth.credentialOf(exchange),
            ActiveChannelThreads.terminalSandboxes(threads, personId));
    return MessagingViews.positioned(Map.of("terminals", listed.value()), listed.seq());
  }

  /**
   * {@code PATCH /v1/threads/{t}/computer}: toggles {@code keep_alive} on the thread's present
   * sandbox for its owner.
   */
  ApiResponse updateComputer(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, Set.of("keep_alive"));
    var keepAlive = JsonBody.optionalBoolean(body, "keep_alive");
    if (keepAlive == null) {
      throw new IllegalArgumentException("keep_alive is required.");
    }
    return MessagingViews.computer(
        turns.computers().setKeepAlive(personId, params.get("thread"), keepAlive));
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
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, Set.of("runner_id", "keep_alive"));
    var runnerId = MessagingRequest.optionalString(body, "runner_id");
    var keepAlive = JsonBody.optionalBoolean(body, "keep_alive");
    var threadId = params.get("thread");
    return MessagingViews.computerBegun(
        threadId, turns.computers().start(personId, threadId, runnerId, keepAlive));
  }

  /**
   * {@code POST /v1/threads/{t}/computer:stop}: the thread's running computer stopped for its
   * owner, off the request; {@code 202} when it begins, {@code 200} when it is stopped already.
   */
  ApiResponse stopComputer(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    var threadId = params.get("thread");
    return MessagingViews.computerBegun(threadId, turns.computers().stop(personId, threadId));
  }

  /**
   * {@code GET /v1/threads/{t}/computer/holdings}: what deleting the thread's stopped computer
   * would lose, looked at now, for its owner, and the word that confirms losing it.
   */
  ApiResponse holdings(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var threadId = params.get("thread");
    return MessagingViews.computer(turns.computers().holdings(personId, threadId));
  }

  /**
   * {@code POST /v1/threads/{t}/computer:delete} {@code { confirm? }}: the thread's stopped
   * computer deleted for its owner, off the request, {@code 202}; refused naming what it holds
   * unless that is what {@code confirm} confirms.
   */
  ApiResponse deleteComputer(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var confirm = MessagingRequest.computerDelete(JsonBody.readMap(exchange));
    var threadId = params.get("thread");
    return MessagingViews.computerBegun(
        threadId, turns.computers().delete(personId, threadId, confirm));
  }

  /**
   * {@code GET /v1/threads/{t}/terminal/sessions}: live terminal sessions on the thread's computer
   * for its owner, agent sessions included, newest first; empty list with state when not running.
   */
  ApiResponse terminalSessions(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var listed =
        computers.terminalSessions(personId, ApiAuth.credentialOf(exchange), params.get("thread"));
    return MessagingViews.positioned(listed.value(), listed.seq());
  }

  /**
   * {@code PATCH /v1/threads/{t}/terminal/sessions/{session}}: sets or clears ({@code null}) the
   * owner's display title for a terminal session in the thread's computer.
   */
  ApiResponse renameTerminalSession(
      String personId, HttpExchange exchange, Map<String, String> params) throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var title = MessagingRequest.renameTerminalSession(JsonBody.readMap(exchange));
    var updated =
        computers.renameTerminalSession(
            personId,
            ApiAuth.credentialOf(exchange),
            params.get("thread"),
            params.get("session"),
            title);
    return MessagingViews.positioned(updated.value(), updated.seq());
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
   * {@code POST /v1/agents/{harness}:sign-in-ticket}: delegated to {@link SignInTicketEndpoint}.
   */
  ApiResponse signInTicket(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    return signIn.handle(personId, exchange, params);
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
