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

/** HTTP router for the durable Sail Artifacts Library under {@code /v1/artifacts}. */
public final class ArtifactsRouter implements HttpHandler, RouteTable {

  private static final String GET = "GET";
  private static final String POST = "POST";
  private static final String PUT = "PUT";
  private static final String DELETE = "DELETE";

  private final ArtifactsService service;
  private final FdeStore fdes;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<MessagingEndpoints.Endpoint>> routes;

  public ArtifactsRouter(
      ArtifactsService service, FdeStore fdes, ApiAuth auth, RateLimitGate rateLimits) {
    this.service = Objects.requireNonNull(service, "service");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.routes = table();
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    var path = ApiRouter.canonical(exchange.getRequestURI());
    ApiExchange.handle(
        exchange,
        () -> {
          auth.require(exchange);
          rateLimits.require(exchange);
          return switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
            case Served.NotFound<MessagingEndpoints.Endpoint> ignored -> throw ApiRouter.notFound();
            case Served.MethodNotAllowed<MessagingEndpoints.Endpoint> ignored ->
                throw ApiRouter.methodNotAllowed();
            case Served.Match<MessagingEndpoints.Endpoint>(var route, var params) ->
                invoke(route, params, exchange);
          };
        });
  }

  private ApiResponse invoke(
      Route<MessagingEndpoints.Endpoint> route, Map<String, String> params, HttpExchange exchange)
      throws IOException {
    var actor = ApiAuth.actorOf(exchange);
    return Actor.call(
        actor,
        () -> {
          route.gate().admit(actor);
          var personId = MessagingEndpoints.personId(fdes);
          try {
            return route.handler().run(personId, exchange, params);
          } catch (MessagingNotFoundException e) {
            throw new ApiException(ErrorCode.NOT_FOUND, e.getMessage());
          } catch (MessagingRefusedException e) {
            throw new ApiException(ErrorCode.FORBIDDEN, e.getMessage());
          } catch (MessagingConflictException e) {
            throw new ApiException(ErrorCode.CONFLICT, e.getMessage());
          }
        });
  }

  private List<Route<MessagingEndpoints.Endpoint>> table() {
    var membership = Gate.MEMBERSHIP;
    var writes = Gate.MEMBERSHIP_WRITES;
    return List.of(
        new Route<>(GET, "/v1/artifacts", membership, service::list),
        new Route<>(POST, "/v1/artifacts/{id}:export", writes, service::exportArtifact),
        new Route<>(POST, "/v1/artifacts/{id}:action", writes, service::widgetAction),
        new Route<>(GET, "/v1/artifacts/{id}/state", membership, service::getWidgetState),
        new Route<>(PUT, "/v1/artifacts/{id}/state", writes, service::putWidgetState),
        new Route<>(GET, "/v1/artifacts/{id}/content", membership, service::content),
        new Route<>(GET, "/v1/artifacts/{id}", membership, service::get),
        new Route<>(DELETE, "/v1/artifacts/{id}", writes, service::delete));
  }
}
