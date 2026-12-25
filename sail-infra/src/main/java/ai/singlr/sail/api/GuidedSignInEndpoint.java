/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.StreamLog;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * HTTP handlers for server-driven guided agent sign-in (P6, WIRE.md §4zk):
 *
 * <ul>
 *   <li>{@code POST /v1/agents/{harness}/sign-in} — start a guided browser sign-in flow
 *   <li>{@code GET /v1/agents/{harness}/sign-in/{id}} — poll flow state (for device-code / resume)
 *   <li>{@code POST /v1/agents/{harness}/sign-in/{id}/code} — submit pasted authorization code
 *   <li>{@code DELETE /v1/agents/{harness}/sign-in/{id}} — cancel an active sign-in flow
 * </ul>
 */
final class GuidedSignInEndpoint {

  private static final int MAX_CODE_CHARS = 4096;

  private final MessagingRouter.Turns turns;
  private final StreamLog streamLog;
  private final ThreadComputers computers;
  private final GuidedSignInManager manager;

  GuidedSignInEndpoint(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      ThreadComputers computers,
      GuidedSignInManager manager) {
    this.turns = Objects.requireNonNull(turns, "turns");
    this.streamLog = stores.streamLog();
    this.computers = Objects.requireNonNull(computers, "computers");
    this.manager = Objects.requireNonNull(manager, "manager");
  }

  static GuidedSignInManager live(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      Optional<TerminalTickets> terminal,
      Optional<ai.singlr.sail.runner.RemoteTerminalRelay> remoteTerminal) {
    return new GuidedSignInManager(
        GuidedSignInPty.live(terminal, remoteTerminal),
        stores.clock(),
        new GuidedSignInCompletion(stores, turns, null));
  }

  static void drainExternalRelay(StreamHub hub, StreamLog log, int batchSize) {
    for (var i = 0; i < 20; i++) {
      if (hub.relayExternalTerminalSessions(log, batchSize) < batchSize) {
        return;
      }
    }
  }

  ApiResponse start(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, Set.of("thread_id"));
    var threadId = MessagingRequest.optionalString(body, "thread_id");
    if (threadId != null) {
      MessagingLimits.requireThreadId(threadId);
    }
    var harness = requireHarness(params.get("harness"));
    requireGuided(harness.displayName(), harness.yamlName(), harness.signIn().flow());
    if (threadId != null) {
      computers.checkLocalThreadOwner(personId, threadId);
    }
    var target = turns.computers().prepareSignIn(personId, harness.yamlName(), threadId);
    if (target.runnerId() == null) {
      turns.ensureLocalSignInAuthMount(target.project() + "-" + target.workspace(), personId);
    }
    var credential = ApiAuth.credentialOf(exchange);
    var handle = computers.handleOf(personId);
    var snapshot = manager.start(personId, credential, handle, harness, threadId, target);
    var bodyMap = toWire(snapshot);
    var response =
        snapshot.state() == GuidedSignInManager.State.COMPLETED
            ? ApiResponse.ok(bodyMap)
            : ApiResponse.created(bodyMap);
    return MessagingViews.at(response, streamLog.position());
  }

  ApiResponse status(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var harness = requireHarness(params.get("harness"));
    var id = params.get("id");
    var snapshot =
        manager
            .status(personId, harness.yamlName(), id)
            .orElseThrow(MessagingNotFoundException::signInFlow);
    return MessagingViews.positioned(toWire(snapshot), streamLog.position());
  }

  ApiResponse submitCode(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, Set.of("code"));
    var code = requireCode(body.get("code"));
    var harness = requireHarness(params.get("harness"));
    var id = params.get("id");
    var outcome =
        manager
            .submitCode(personId, harness.yamlName(), id, code)
            .orElseThrow(MessagingNotFoundException::signInFlow);
    return mapSubmitOutcome(outcome, streamLog.position());
  }

  ApiResponse cancel(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var harness = requireHarness(params.get("harness"));
    var id = params.get("id");
    if (!manager.cancel(personId, harness.yamlName(), id)) {
      throw MessagingNotFoundException.signInFlow();
    }
    return ApiResponse.noContent()
        .withHeader(MessagingViews.SEQ_HEADER, Long.toString(streamLog.position()));
  }

  private static Harness requireHarness(String raw) {
    try {
      return Harnesses.of(raw);
    } catch (IllegalArgumentException unknown) {
      throw MessagingNotFoundException.agent(raw);
    }
  }

  static void requireGuided(
      String displayName, String yamlName, ai.singlr.sail.harness.SignIn.Flow flow) {
    if (!flow.guided()) {
      throw new MessagingConflictException(
          displayName
              + " requires a terminal to sign in; use POST /v1/agents/"
              + yamlName
              + ":sign-in-ticket instead.");
    }
  }

  static ApiResponse mapSubmitOutcome(GuidedSignInManager.SubmitOutcome outcome, long seq) {
    return switch (outcome) {
      case GuidedSignInManager.SubmitOutcome.Completed(var snapshot) ->
          MessagingViews.positioned(toWire(snapshot), seq);
      case GuidedSignInManager.SubmitOutcome.Retryable(var message) ->
          throw new ApiException(ErrorCode.INVALID_REQUEST, message);
      case GuidedSignInManager.SubmitOutcome.Terminal(var message) ->
          throw new MessagingConflictException(message);
      case GuidedSignInManager.SubmitOutcome.NotAcceptingCode(var message) ->
          throw new MessagingConflictException(message);
      case GuidedSignInManager.SubmitOutcome.Busy() ->
          throw new ApiException(
              ErrorCode.SIGN_IN_BUSY, "A code is already being verified for this sign-in.");
      case GuidedSignInManager.SubmitOutcome.TimedOut(var message) ->
          throw new ApiException(ErrorCode.SIGN_IN_TIMED_OUT, message);
    };
  }

  static String requireCode(Object raw) {
    if (!(raw instanceof String text)) {
      throw new IllegalArgumentException("Paste the authorization code from your browser.");
    }
    var trimmed = trimAsciiHorizontalSpace(text);
    if (trimmed.isEmpty()) {
      throw new IllegalArgumentException("Paste the authorization code from your browser.");
    }
    if (GuidedSignInUrls.hasDisallowedControl(trimmed)) {
      throw new IllegalArgumentException(
          "The authorization code must be a single line with no control characters.");
    }
    if (trimmed.length() > MAX_CODE_CHARS) {
      throw new IllegalArgumentException("The authorization code is too long.");
    }
    return trimmed;
  }

  private static String trimAsciiHorizontalSpace(String text) {
    var start = 0;
    var end = text.length();
    while (start < end && (text.charAt(start) == ' ' || text.charAt(start) == '\t')) {
      start++;
    }
    while (end > start && (text.charAt(end - 1) == ' ' || text.charAt(end - 1) == '\t')) {
      end--;
    }
    return text.substring(start, end);
  }

  private static Map<String, Object> toWire(GuidedSignInManager.Snapshot snapshot) {
    var body = new LinkedHashMap<String, Object>();
    body.put("id", snapshot.id());
    body.put("harness", snapshot.harness());
    body.put("state", snapshot.state().wire());
    if (!snapshot.state().terminal() && snapshot.url() != null) {
      body.put("url", snapshot.url());
    }
    if (!snapshot.state().terminal() && snapshot.userCode() != null) {
      body.put("user_code", snapshot.userCode());
    }
    body.put("code_required", snapshot.codeRequired());
    if (!snapshot.state().terminal() && snapshot.codeHint() != null) {
      body.put("code_hint", snapshot.codeHint());
    }
    if (!snapshot.state().terminal() && snapshot.hint() != null) {
      body.put("hint", snapshot.hint());
    }
    if (snapshot.error() != null) {
      body.put("error", snapshot.error());
    }
    if (!snapshot.state().terminal() && snapshot.expiresAt() != null) {
      body.put("expires_at", DateTimeUtils.format(snapshot.expiresAt()));
    }
    return body;
  }
}
