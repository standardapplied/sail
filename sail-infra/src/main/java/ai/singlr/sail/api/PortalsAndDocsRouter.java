/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * HTTP router for Native Portals, ZFS Checkpoints/Undo and Workspace Document Redline Diff under
 * {@code /v1/threads/{thread}/...}. Mounted on {@link SailApiServer} ahead of {@link
 * MessagingRouter} so portal proxy routes can authenticate with a scoped {@code sail_portal} cookie
 * while delegating every other {@code /v1/threads/...} request cleanly to {@link MessagingRouter}.
 */
public final class PortalsAndDocsRouter implements HttpHandler, RouteTable {

  private static final String GET = "GET";
  private static final String POST = "POST";
  private static final String DELETE = "DELETE";
  private static final String THREAD = "/v1/threads/{thread}";

  private sealed interface Action {

    record Json(MessagingEndpoints.Endpoint endpoint) implements Action {}

    record Proxy() implements Action {}
  }

  private final PortalsAndDocs services;
  private final ArtifactsService artifacts;
  private final FdeStore fdes;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final HttpHandler fallback;
  private final List<Route<Action>> routes;

  public PortalsAndDocsRouter(
      PortalsAndDocs services,
      ArtifactsService artifacts,
      FdeStore fdes,
      ApiAuth auth,
      RateLimitGate rateLimits,
      HttpHandler fallback) {
    this.services = Objects.requireNonNull(services, "services");
    this.artifacts = Objects.requireNonNull(artifacts, "artifacts");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.fallback = Objects.requireNonNull(fallback, "fallback");
    this.routes = table();
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    var path = ApiRouter.canonical(exchange.getRequestURI());
    switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
      case Served.NotFound<Action> ignored -> fallback.handle(exchange);
      case Served.MethodNotAllowed<Action> ignored ->
          ApiExchange.handle(
              exchange,
              () -> {
                auth.require(exchange);
                rateLimits.require(exchange);
                throw ApiRouter.methodNotAllowed();
              });
      case Served.Match<Action>(var route, var params) ->
          ApiExchange.handle(exchange, () -> invoke(route, params, exchange));
    }
  }

  private ApiResponse invoke(Route<Action> route, Map<String, String> params, HttpExchange exchange)
      throws IOException {
    return switch (route.handler()) {
      case Action.Proxy ignored -> {
        translate(
            () -> {
              var personId =
                  services.portals().authenticateProxyCaller(exchange, params, auth, route.gate());
              rateLimits.require(exchange);
              services.portals().proxyAuthorized(exchange, personId, params);
              return null;
            });
        yield null;
      }
      case Action.Json(var endpoint) -> {
        auth.require(exchange);
        rateLimits.require(exchange);
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              route.gate().admit(actor);
              var personId = MessagingEndpoints.personId(fdes);
              return translate(() -> endpoint.run(personId, exchange, params));
            });
      }
    };
  }

  @FunctionalInterface
  private interface Call {
    ApiResponse run() throws IOException;
  }

  private static ApiResponse translate(Call call) throws IOException {
    try {
      return call.run();
    } catch (MessagingNotFoundException e) {
      throw new ApiException(ErrorCode.NOT_FOUND, e.getMessage());
    } catch (MessagingRefusedException e) {
      throw new ApiException(ErrorCode.FORBIDDEN, e.getMessage());
    } catch (MessagingConflictException e) {
      throw new ApiException(ErrorCode.CONFLICT, e.getMessage());
    }
  }

  private List<Route<Action>> table() {
    var portals = services.portals();
    var checkpoints = services.checkpoints();
    var documents = services.documents();
    var membership = Gate.MEMBERSHIP;
    var writes = Gate.MEMBERSHIP_WRITES;
    var proxy = new Action.Proxy();
    return List.of(
        json(
            GET,
            THREAD + "/portals",
            membership,
            (personId, exchange, params) ->
                portals.listPortals(personId, exchange, params, rateLimits)),
        json(
            POST,
            THREAD + "/portals/{port}:session",
            writes,
            (personId, exchange, params) ->
                portals.createSession(personId, exchange, params, rateLimits)),
        new Route<>(Route.ANY, THREAD + "/portals/{port}", writes, proxy),
        new Route<>(Route.ANY, THREAD + "/portals/{port}/{path...}", writes, proxy),
        json(GET, THREAD + "/computer/checkpoints", membership, checkpoints::list),
        json(POST, THREAD + "/computer/checkpoints", writes, checkpoints::create),
        json(POST, THREAD + "/computer/checkpoints/{id}:restore", writes, checkpoints::restore),
        json(DELETE, THREAD + "/computer/checkpoints/{id}", writes, checkpoints::delete),
        json(GET, THREAD + "/documents", membership, documents::listDocuments),
        json(GET, THREAD + "/documents/diff", membership, documents::diffDocument),
        json(GET, THREAD + "/documents/content", membership, documents::streamDocumentContent),
        json(GET, THREAD + "/artifacts", membership, artifacts::listThreadArtifacts),
        json(POST, THREAD + "/artifacts", writes, artifacts::publishThreadArtifact));
  }

  private static Route<Action> json(
      String method, String pattern, Gate gate, MessagingEndpoints.Endpoint endpoint) {
    return new Route<>(method, pattern, gate, new Action.Json(endpoint));
  }
}
