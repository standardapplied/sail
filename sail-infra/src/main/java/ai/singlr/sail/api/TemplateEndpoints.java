/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.TemplateEdits;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.function.Supplier;

/**
 * HTTP handlers for a channel's template (V5a2): its build and its edit session, each answered at
 * once and finished by {@code environment.changed} (rule 19), and the terminal ticket into it, its
 * editor's alone (rule 27). Invoked through {@link MessagingEndpoints#invoke}, so they share its
 * person resolution and refusal ladder.
 */
final class TemplateEndpoints {

  private static final Set<String> SAVE_FIELDS = Set.of("note");
  private static final Set<String> TAKE_OVER_FIELDS = Set.of("from");

  private final Environments environments;
  private final Optional<TerminalTickets> terminal;

  TemplateEndpoints(Environments environments, Optional<TerminalTickets> terminal) {
    this.environments = Objects.requireNonNull(environments, "environments");
    this.terminal = Objects.requireNonNull(terminal, "terminal");
  }

  ApiResponse build(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    bare(exchange);
    return answered(() -> environments.build(personId, params.get("channel")));
  }

  ApiResponse edit(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    bare(exchange);
    return asked(personId, params, new TemplateEdits.Ask.Open());
  }

  ApiResponse save(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var note = parseSaveNote(exchange);
    return asked(personId, params, new TemplateEdits.Ask.Save(note));
  }

  static String parseSaveNote(HttpExchange exchange) throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, SAVE_FIELDS);
    try {
      return TemplateEdit.validateNote(MessagingRequest.optionalString(body, "note"));
    } catch (IllegalArgumentException refused) {
      throw ApiException.field(
          ErrorCode.INVALID_REQUEST, refused.getMessage(), "note", refused.getMessage(), refused);
    }
  }

  static String parseTakeOverFrom(HttpExchange exchange) throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, TAKE_OVER_FIELDS);
    return MessagingRequest.requireString(body, "from");
  }

  static void bare(HttpExchange exchange) throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
  }

  ApiResponse discard(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    bare(exchange);
    return asked(personId, params, new TemplateEdits.Ask.Discard());
  }

  ApiResponse takeOver(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    return asked(personId, params, new TemplateEdits.Ask.TakeOver(parseTakeOverFrom(exchange)));
  }

  /**
   * {@code POST …/environment/template/terminal:ticket}: a ticket to the template's terminal for
   * the editor of its open edit. The terminal host decides the same again as it issues it.
   */
  ApiResponse terminalTicket(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    Gate.MEMBERSHIP_WRITES.admit(Actor.current());
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var asked = MessagingRequest.terminalTicket(JsonBody.readMap(exchange));
    var typed = environments.typed(personId, params.get("channel"));
    var door = terminal.orElseThrow(TerminalTickets::notOffered);
    environments.resumed(personId, typed.value());
    return MessagingViews.ticket(
        ThreadComputers.seated(
            door,
            ApiAuth.credentialOf(exchange),
            Actor.current().handle(),
            new ThreadComputers.Seat(
                new ComputerMaker.Place(typed.value(), PtyMessage.TEMPLATE_PLACE),
                "this channel's template",
                typed.seq()),
            asked.session(),
            asked.open()));
  }

  private ApiResponse asked(String personId, Map<String, String> params, TemplateEdits.Ask ask) {
    return answered(() -> environments.edit(personId, params.get("channel"), ask));
  }

  /** {@code 202} the environment when the verb began something, {@code 200} when it did not. */
  private static ApiResponse answered(Supplier<EnvironmentStore.Asked> verb) {
    try {
      var asked = verb.get();
      return MessagingViews.at(
          asked.began()
              ? new ApiResponse(202, ApiJson.withSchema(asked.environment()))
              : ApiResponse.ok(asked.environment()),
          asked.seq());
    } catch (EnvironmentStore.NoEngine none) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, none.getMessage());
    }
  }
}
