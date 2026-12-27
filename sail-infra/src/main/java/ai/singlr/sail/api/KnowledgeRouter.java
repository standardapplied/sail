/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.KnowledgeStore;
import ai.singlr.sail.store.KnowledgeTree;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/** HTTP router for Sail Knowledge &amp; Shared Memory under {@code /v1/knowledge}. */
public final class KnowledgeRouter implements HttpHandler, RouteTable {

  private static final String GET = "GET";
  private static final String POST = "POST";
  private static final String PUT = "PUT";
  private static final String PATCH = "PATCH";
  private static final String DELETE = "DELETE";

  private final KnowledgeService service;
  private final FdeStore fdes;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<MessagingEndpoints.Endpoint>> routes;

  public KnowledgeRouter(
      KnowledgeService service, FdeStore fdes, ApiAuth auth, RateLimitGate rateLimits) {
    this.service = Objects.requireNonNull(service, "service");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.routes = table();
  }

  /** Constructs a {@link KnowledgeRouter} wired to {@code stores}. */
  static KnowledgeRouter of(MessagingRouter.Stores stores, ApiAuth auth, RateLimitGate rateLimits) {
    var store =
        new KnowledgeStore(
            stores.db(), new BlobStore(stores.db()), stores.streamLog(), stores.clock());
    return new KnowledgeRouter(
        new KnowledgeService(stores, store, new KnowledgeTree(stores.db())),
        stores.fdes(),
        auth,
        rateLimits);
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
        new Route<>(GET, "/v1/knowledge", membership, service::list),
        new Route<>(GET, "/v1/knowledge/counts", membership, service::counts),
        new Route<>(GET, "/v1/knowledge/grep", membership, service::grep),
        new Route<>(GET, "/v1/knowledge/file", membership, service::getByPath),
        new Route<>(PUT, "/v1/knowledge/file", writes, service::writeFile),
        new Route<>(POST, "/v1/knowledge/file:append", writes, service::appendFile),
        new Route<>(POST, "/v1/knowledge/{id}:append", writes, service::appendById),
        new Route<>(POST, "/v1/knowledge/{id}:restore", writes, service::restoreFile),
        new Route<>(GET, "/v1/knowledge/{id}/revisions", membership, service::revisions),
        new Route<>(GET, "/v1/knowledge/{id}/diff", membership, service::diff),
        new Route<>(GET, "/v1/knowledge/{id}", membership, service::getById),
        new Route<>(PATCH, "/v1/knowledge/{id}", writes, service::patchMeta),
        new Route<>(DELETE, "/v1/knowledge/{id}", writes, service::deleteFile));
  }
}
