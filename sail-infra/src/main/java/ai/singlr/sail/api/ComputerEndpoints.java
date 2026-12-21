/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ActiveChannelThreads;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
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
  private final Optional<TerminalTickets> terminal;
  private final Optional<ai.singlr.sail.runner.RemoteTerminalRelay> remoteTerminal;

  ComputerEndpoints(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      Optional<TerminalTickets> terminal,
      Optional<ai.singlr.sail.runner.RemoteTerminalRelay> remoteTerminal) {
    this.turns = Objects.requireNonNull(turns, "turns");
    this.threads = stores.threads();
    this.terminal = Objects.requireNonNull(terminal, "terminal");
    this.remoteTerminal = Objects.requireNonNull(remoteTerminal, "remoteTerminal");
    var titles = new TerminalSessionTitleStore(stores.db(), stores.streamLog(), stores.clock());
    this.computers =
        new ThreadComputers(
            stores.computers(),
            titles,
            stores.fdes(),
            terminal,
            new RemoteThreadTerminals(stores.runners(), remoteTerminal, titles, turns),
            turns);
  }

  /**
   * {@code GET /v1/running}: caller's own threads with a starting or running computer, plus visible
   * threads whose agent turn is open, optionally cursor-paged via {@code before} and {@code limit}
   * (K5f).
   */
  ApiResponse running(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("before", "limit"));
    var page =
        ActiveChannelThreads.runningPage(
            threads, personId, MessagingRequest.before(query), MessagingRequest.limit(query));
    return MessagingViews.threads(page);
  }

  /**
   * {@code GET /v1/terminals}: caller's own running thread computers with their thread state and
   * live terminal sessions.
   */
  ApiResponse terminals(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var listed =
        computers.terminals(
            personId, ApiAuth.credentialOf(exchange), threads.runningActive(personId));
    return MessagingViews.positioned(Map.of("terminals", listed.value()), listed.seq());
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
    MessagingRequest.rejectUnknown(body, Set.of("runner_id"));
    var runnerId = MessagingRequest.optionalString(body, "runner_id");
    var threadId = params.get("thread");
    return MessagingViews.computerBegun(
        threadId, turns.computers().start(personId, threadId, runnerId));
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
   * {@code POST /v1/agents/{harness}:sign-in-ticket}: a single-use terminal ticket to run {@code
   * harness}'s interactive subscription sign-in for the caller, optionally using {@code thread_id}.
   */
  ApiResponse signInTicket(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, Set.of("thread_id"));
    var threadId = MessagingRequest.optionalString(body, "thread_id");
    if (threadId != null) {
      MessagingLimits.requireThreadId(threadId);
    }
    Gate.MEMBERSHIP_WRITES.admit(Actor.current());
    var harness = requireSignInHarness(params.get("harness"));
    if (threadId != null) {
      computers.checkLocalThreadOwner(personId, threadId);
    }
    var target = turns.computers().prepareSignIn(personId, harness, threadId);
    TicketResponse ticket;
    if (target.runnerId() != null) {
      var relay = remoteTerminal.orElseThrow(TerminalTickets::notOffered);
      ticket =
          RemoteThreadTerminals.issueTicket(
              relay,
              target.runnerId(),
              personId,
              computers.handleOf(personId),
              "open",
              target.project(),
              target.workspace(),
              null);
    } else {
      var door = terminal.orElseThrow(TerminalTickets::notOffered);
      ticket =
          door.issue(
              ApiAuth.credentialOf(exchange),
              Map.of(
                  "action", "open", "project", target.project(), "workspace", target.workspace()));
    }
    var id = Ids.newId().toString();
    var sessionName = "signin-" + id.substring(id.length() - 8);
    var responseBody =
        new ThreadComputers.Ticket(
                ticket,
                Optional.of(new ThreadComputers.Ticket.Session(sessionName, true)),
                new ComputerMaker.Place(target.project(), target.workspace()),
                target.seq())
            .toMap();
    responseBody.put("harness", harness);
    return MessagingViews.at(ApiResponse.created(responseBody), target.seq());
  }

  private static String requireSignInHarness(String harnessName) {
    try {
      return Harnesses.of(harnessName).yamlName();
    } catch (IllegalArgumentException unknown) {
      throw MessagingNotFoundException.agent(harnessName);
    }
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
