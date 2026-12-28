/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.TemplateEdits;
import ai.singlr.sail.store.TemplateStore;
import ai.singlr.sail.store.TemplateViews;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.function.Supplier;

/**
 * HTTP router for first-class named, shareable sandbox Templates ({@code /v1/templates*}) and their
 * build/edit/terminal lifecycle verbs.
 */
final class TemplatesRouter implements HttpHandler, RouteTable {

  private static final Set<String> CREATE_FIELDS =
      Set.of("slug", "name", "description", "repositories", "computer", "is_default");
  private static final Set<String> UPDATE_FIELDS =
      Set.of("name", "description", "repositories", "computer", "is_default");

  private final NamedTemplateOps ops;
  private final TemplateStore templates;
  private final TemplateViews views;
  private final FdeStore fdes;
  private final Optional<TerminalTickets> terminal;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<MessagingEndpoints.Endpoint>> routes;

  TemplatesRouter(
      NamedTemplateOps ops,
      FdeStore fdes,
      Optional<TerminalTickets> terminal,
      ApiAuth auth,
      RateLimitGate rateLimits) {
    this.ops = Objects.requireNonNull(ops, "ops");
    this.templates = ops.store();
    this.views = ops.views();
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.terminal = Objects.requireNonNull(terminal, "terminal");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    var base = "/v1/templates";
    var one = base + "/{template}";
    this.routes =
        List.of(
            new Route<>("GET", base, Gate.MEMBERSHIP, this::list),
            new Route<>("POST", base, Gate.MEMBERSHIP_WRITES, this::create),
            new Route<>("POST", one + ":build", Gate.MEMBERSHIP_WRITES, this::build),
            new Route<>("POST", one + ":edit", Gate.MEMBERSHIP_WRITES, this::edit),
            new Route<>("POST", one + ":save", Gate.MEMBERSHIP_WRITES, this::save),
            new Route<>("POST", one + ":discard", Gate.MEMBERSHIP_WRITES, this::discard),
            new Route<>("POST", one + ":take-over", Gate.MEMBERSHIP_WRITES, this::takeOver),
            new Route<>("POST", one + "/terminal:ticket", Gate.TERMINAL, this::terminalTicket),
            new Route<>("GET", one, Gate.MEMBERSHIP, this::get),
            new Route<>("PUT", one, Gate.MEMBERSHIP_WRITES, this::update),
            new Route<>("DELETE", one, Gate.MEMBERSHIP_WRITES, this::delete));
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    ApiExchange.handle(exchange, () -> route(exchange));
  }

  private ApiResponse route(HttpExchange exchange) throws Exception {
    auth.require(exchange);
    rateLimits.require(exchange);
    var path = ApiRouter.canonical(exchange.getRequestURI());
    return switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
      case Served.NotFound<MessagingEndpoints.Endpoint> none -> throw ApiRouter.notFound();
      case Served.MethodNotAllowed<MessagingEndpoints.Endpoint> wrong ->
          throw ApiRouter.methodNotAllowed();
      case Served.Match<MessagingEndpoints.Endpoint>(var route, var params) -> {
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              route.gate().admit(actor);
              var personId = MessagingEndpoints.personId(fdes);
              return invoke(route.handler(), personId, exchange, params);
            });
      }
    };
  }

  private ApiResponse invoke(
      MessagingEndpoints.Endpoint endpoint,
      String personId,
      HttpExchange exchange,
      Map<String, String> params)
      throws IOException {
    try {
      return endpoint.run(personId, exchange, params);
    } catch (MessagingNotFoundException e) {
      throw new ApiException(ErrorCode.NOT_FOUND, e.getMessage());
    } catch (MessagingRefusedException e) {
      throw new ApiException(ErrorCode.FORBIDDEN, e.getMessage());
    } catch (MessagingConflictException e) {
      throw new ApiException(ErrorCode.CONFLICT, e.getMessage());
    } catch (EnvironmentStore.Stale e) {
      throw new ApiException(ErrorCode.PRECONDITION_FAILED, e.getMessage());
    } catch (EnvironmentStore.NoEngine e) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, e.getMessage());
    }
  }

  private ApiResponse list(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var listed = ops.withFacts(facts -> views.listRendered(personId, facts));
    return MessagingViews.positioned(Map.of("templates", listed.value()), listed.seq());
  }

  private ApiResponse get(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var slug = params.get("template");
    var found = ops.withFacts(facts -> views.readRendered(personId, slug, facts));
    return MessagingViews.positioned(found.value(), found.seq());
  }

  private ApiResponse create(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, CREATE_FIELDS);
    var slug = MessagingRequest.requireString(body, "slug");
    var name = MessagingRequest.optionalString(body, "name");
    var description = MessagingRequest.optionalString(body, "description");
    var makeDefault = Boolean.TRUE.equals(JsonBody.optionalBoolean(body, "is_default"));
    if (makeDefault) {
      Gate.PEOPLE.admit(Actor.current());
    }
    var initial =
        body.containsKey("repositories") || body.containsKey("computer")
            ? EnvironmentRequest.parseDefinitionFields(body, "")
            : null;
    var created = templates.create(slug, name, description, initial, makeDefault);
    var rendered = ops.withFacts(facts -> views.render(created.value(), personId, facts));
    return MessagingViews.at(ApiResponse.created(rendered), created.seq());
  }

  private ApiResponse update(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, UPDATE_FIELDS);
    if (body.isEmpty()) {
      throw new IllegalArgumentException(
          "At least one of name, description, repositories, computer or is_default is required.");
    }
    var slug = params.get("template");
    var name = body.containsKey("name") ? MessagingRequest.requireString(body, "name") : null;
    var description =
        body.containsKey("description")
            ? Objects.requireNonNullElse(MessagingRequest.optionalString(body, "description"), "")
            : null;
    var makeDefault = JsonBody.optionalBoolean(body, "is_default");
    if (makeDefault != null) {
      Gate.PEOPLE.admit(Actor.current());
    }
    var ifMatch =
        ProjectDefinitionOperations.unquoted(exchange.getRequestHeaders().getFirst("If-Match"));
    var changesDefinition = body.containsKey("repositories") || body.containsKey("computer");
    if (changesDefinition && ifMatch == null) {
      throw new IllegalArgumentException(
          "If-Match is required when changing repositories or computer.");
    }
    var change = changesDefinition ? EnvironmentRequest.parseDefinitionFields(body, ifMatch) : null;
    var updated = ops.update(slug, name, description, change, makeDefault, ifMatch);
    var rendered = ops.withFacts(facts -> views.render(updated.template(), personId, facts));
    return MessagingViews.positioned(rendered, updated.seq());
  }

  private ApiResponse delete(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var slug = params.get("template");
    var deleted = templates.delete(slug);
    return MessagingViews.positioned(
        Map.of("deleted", deleted.value(), "slug", slug), deleted.seq());
  }

  private ApiResponse build(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    TemplateEndpoints.bare(exchange);
    var slug = params.get("template");
    return answered(personId, slug, () -> ops.build(slug));
  }

  private ApiResponse edit(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    TemplateEndpoints.bare(exchange);
    var slug = params.get("template");
    return answered(personId, slug, () -> ops.edit(personId, slug, new TemplateEdits.Ask.Open()));
  }

  private ApiResponse save(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var note = TemplateEndpoints.parseSaveNote(exchange);
    var slug = params.get("template");
    return answered(
        personId, slug, () -> ops.edit(personId, slug, new TemplateEdits.Ask.Save(note)));
  }

  private ApiResponse discard(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    TemplateEndpoints.bare(exchange);
    var slug = params.get("template");
    return answered(
        personId, slug, () -> ops.edit(personId, slug, new TemplateEdits.Ask.Discard()));
  }

  private ApiResponse takeOver(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var from = TemplateEndpoints.parseTakeOverFrom(exchange);
    var slug = params.get("template");
    return answered(
        personId, slug, () -> ops.edit(personId, slug, new TemplateEdits.Ask.TakeOver(from)));
  }

  private ApiResponse terminalTicket(
      String personId, HttpExchange exchange, Map<String, String> params) throws IOException {
    Gate.MEMBERSHIP_WRITES.admit(Actor.current());
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var asked = MessagingRequest.terminalTicket(JsonBody.readMap(exchange));
    var slug = params.get("template");
    var typed = ops.typed(personId, slug);
    var door = terminal.orElseThrow(TerminalTickets::notOffered);
    ops.resumed(personId, typed.value());
    return MessagingViews.ticket(
        ThreadComputers.seated(
            door,
            ApiAuth.credentialOf(exchange),
            Actor.current().handle(),
            new ThreadComputers.Seat(
                new ComputerMaker.Place(typed.value(), PtyMessage.TEMPLATE_PLACE),
                "template " + slug,
                typed.seq()),
            asked.session(),
            asked.open()));
  }

  private ApiResponse answered(
      String personId, String slug, Supplier<EnvironmentStore.Asked> verb) {
    var asked = verb.get();
    var rendered = ops.withFacts(facts -> views.readRendered(personId, slug, facts));
    return MessagingViews.at(
        asked.began()
            ? new ApiResponse(202, ApiJson.withSchema(rendered.value()))
            : ApiResponse.ok(rendered.value()),
        asked.seq());
  }
}
