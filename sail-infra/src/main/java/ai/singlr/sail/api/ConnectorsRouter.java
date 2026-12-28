/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.connector.ConnectorHealthChecker;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorValidator;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.PreconditionConflictException;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * HTTP router for Sail connectors across org ({@code company}), channel ({@code channel}), and
 * personal ({@code person}) scopes, box-wide OAuth app registrations, and CSRF-hardened OAuth 2.0
 * PKCE start, callback, and native-completion flows.
 */
public final class ConnectorsRouter implements HttpHandler, RouteTable {

  private static final Gate OAUTH_CALLBACK = Gate.unauthenticated("the OAuth connector callback");

  @FunctionalInterface
  private interface Endpoint {
    ApiResponse run(HttpExchange exchange, Map<String, String> params) throws IOException;
  }

  private final FdeStore fdes;
  private final OAuthAppStore oauthApps;
  private final ConnectorStore connectors;
  private final OAuthTokenClient oauthClient;
  private final ConnectorOAuthFlow oauthFlow;
  private final ConnectorHealthChecker healthChecker;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<Endpoint>> routes;

  public ConnectorsRouter(
      FdeStore fdes,
      OAuthAppStore oauthApps,
      ConnectorStore connectors,
      OAuthTokenClient oauthClient,
      PendingOAuthStore pendingAuths,
      String defaultOrigin,
      ConnectorHealthChecker healthChecker,
      ApiAuth auth,
      RateLimitGate rateLimits) {
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.oauthApps = Objects.requireNonNull(oauthApps, "oauthApps");
    this.connectors = Objects.requireNonNull(connectors, "connectors");
    this.oauthClient = Objects.requireNonNull(oauthClient, "oauthClient");
    this.oauthFlow =
        new ConnectorOAuthFlow(
            fdes,
            oauthApps,
            connectors,
            oauthClient,
            Objects.requireNonNull(pendingAuths, "pendingAuths"),
            ConnectorValidator.validateRedirectBaseUrl(defaultOrigin));
    this.healthChecker = Objects.requireNonNull(healthChecker, "healthChecker");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.routes =
        List.of(
            new Route<>("GET", "/v1/plugins/catalog", Gate.MEMBERSHIP, this::pluginCatalog),
            new Route<>("GET", "/v1/connectors/oauth-apps", Gate.PEOPLE, this::listOAuthApps),
            new Route<>(
                "PUT", "/v1/connectors/oauth-apps/{provider}", Gate.PEOPLE, this::upsertOAuthApp),
            new Route<>(
                "DELETE",
                "/v1/connectors/oauth-apps/{provider}",
                Gate.PEOPLE,
                this::deleteOAuthApp),
            new Route<>(
                "GET", ConnectorOAuthFlow.CALLBACK_PATH, OAUTH_CALLBACK, this::oauthCallback),
            new Route<>(
                "POST",
                "/v1/connectors/oauth:start",
                Gate.PEOPLE,
                (ex, p) -> startOAuth(ex, false)),
            new Route<>(
                "POST",
                "/v1/connectors/oauth:complete",
                Gate.PEOPLE,
                (ex, p) -> completeOAuth(ex, false)),
            new Route<>("GET", "/v1/connectors", Gate.MEMBERSHIP, this::listOrgAndChannel),
            new Route<>(
                "POST", "/v1/connectors", Gate.PEOPLE, (ex, p) -> createConnector(ex, false)),
            new Route<>(
                "POST",
                "/v1/connectors/{id}:test",
                Gate.PEOPLE,
                (ex, p) -> testConnector(p, false)),
            new Route<>(
                "GET", "/v1/connectors/{id}", Gate.MEMBERSHIP, (ex, p) -> getConnector(p, false)),
            new Route<>(
                "PUT",
                "/v1/connectors/{id}",
                Gate.PEOPLE,
                (ex, p) -> updateConnector(ex, p, false)),
            new Route<>(
                "DELETE", "/v1/connectors/{id}", Gate.PEOPLE, (ex, p) -> deleteConnector(p, false)),
            new Route<>(
                "GET",
                "/v1/channels/{channel}/connectors",
                Gate.MEMBERSHIP,
                this::listChannelConnectors),
            new Route<>(
                "POST",
                "/v1/me/connectors/oauth:start",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> startOAuth(ex, true)),
            new Route<>(
                "POST",
                "/v1/me/connectors/oauth:complete",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> completeOAuth(ex, true)),
            new Route<>("GET", "/v1/me/connectors", Gate.MEMBERSHIP, this::listPersonal),
            new Route<>(
                "POST",
                "/v1/me/connectors",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> createConnector(ex, true)),
            new Route<>(
                "POST",
                "/v1/me/connectors/{id}:test",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> testConnector(p, true)),
            new Route<>(
                "GET", "/v1/me/connectors/{id}", Gate.MEMBERSHIP, (ex, p) -> getConnector(p, true)),
            new Route<>(
                "PUT",
                "/v1/me/connectors/{id}",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> updateConnector(ex, p, true)),
            new Route<>(
                "DELETE",
                "/v1/me/connectors/{id}",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> deleteConnector(p, true)));
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    ApiExchange.handle(exchange, () -> route(exchange));
  }

  /**
   * Dispatches an already-authenticated request delegated from {@code /v1/channels}, returning
   * {@code null} when no connector route matches the path.
   */
  ApiResponse tryDispatchAuthenticated(HttpExchange exchange) throws Exception {
    var path = ApiRouter.canonical(exchange.getRequestURI());
    return switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
      case Served.NotFound<Endpoint> none -> null;
      case Served.MethodNotAllowed<Endpoint> wrong -> throw ApiRouter.methodNotAllowed();
      case Served.Match<Endpoint>(var matched, var params) -> {
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              matched.gate().admit(actor);
              return invoke(matched.handler(), exchange, params);
            });
      }
    };
  }

  private ApiResponse route(HttpExchange exchange) throws Exception {
    var path = ApiRouter.canonical(exchange.getRequestURI());
    var served = RouteTable.serve(routes, exchange.getRequestMethod(), path);
    if (served instanceof Served.Match<Endpoint>(var matched, var params)
        && matched.gate() instanceof Gate.Unauthenticated) {
      rateLimits.requireAuthByAddress(exchange);
      return invoke(matched.handler(), exchange, params);
    }
    auth.require(exchange);
    rateLimits.require(exchange);
    return switch (served) {
      case Served.NotFound<Endpoint> none -> throw ApiRouter.notFound();
      case Served.MethodNotAllowed<Endpoint> wrong -> throw ApiRouter.methodNotAllowed();
      case Served.Match<Endpoint>(var matched, var params) -> {
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              matched.gate().admit(actor);
              return invoke(matched.handler(), exchange, params);
            });
      }
    };
  }

  private ApiResponse invoke(Endpoint endpoint, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    try {
      return endpoint.run(exchange, params);
    } catch (MessagingNotFoundException e) {
      throw new ApiException(ErrorCode.NOT_FOUND, e.getMessage());
    } catch (PreconditionConflictException e) {
      return Preconditions.conflictResponse(e);
    } catch (MessagingConflictException e) {
      throw new ApiException(ErrorCode.CONFLICT, e.getMessage());
    }
  }

  private ApiResponse listOAuthApps(HttpExchange exchange, Map<String, String> params) {
    var positioned = oauthApps.listPositioned();
    return MessagingViews.at(
        ConnectorsViews.oauthAppsResponse(positioned.value()), positioned.seq());
  }

  private ApiResponse upsertOAuthApp(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var provider = ConnectorsViews.parseProviderParam(params.get("provider"));
    var saved =
        oauthApps.upsertPositioned(
            Actor.current().handle(),
            provider,
            ConnectorsViews.parseUpsertOAuthApp(JsonBody.readMap(exchange)));
    return MessagingViews.at(ConnectorsViews.oauthAppResponse(200, saved.value()), saved.seq());
  }

  private ApiResponse deleteOAuthApp(HttpExchange exchange, Map<String, String> params) {
    var provider = ConnectorsViews.parseProviderParam(params.get("provider"));
    var seq = oauthApps.deletePositioned(provider);
    return MessagingViews.at(ApiResponse.noContent(), seq);
  }

  private ApiResponse listOrgAndChannel(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    var positioned = connectors.listOrgAndVisibleChannelsPositioned(personId);
    return MessagingViews.at(
        ConnectorsViews.connectorsResponse(positioned.value()), positioned.seq());
  }

  private ApiResponse listChannelConnectors(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    var positioned = connectors.listChannelPositioned(personId, params.get("channel"));
    return MessagingViews.at(
        ConnectorsViews.connectorsResponse(positioned.value()), positioned.seq());
  }

  private ApiResponse listPersonal(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    var positioned = connectors.listPersonalPositioned(personId);
    return MessagingViews.at(
        ConnectorsViews.connectorsResponse(positioned.value()), positioned.seq());
  }

  private ApiResponse getConnector(Map<String, String> params, boolean personal) {
    var personId = MessagingEndpoints.personId(fdes);
    var positioned = connectors.findVisiblePositioned(params.get("id"), personal, personId);
    return MessagingViews.at(
        ConnectorsViews.connectorResponse(200, positioned.value()), positioned.seq());
  }

  private ApiResponse createConnector(HttpExchange exchange, boolean personal) throws IOException {
    var personId = personal ? MessagingEndpoints.personId(fdes) : null;
    var spec = ConnectorsViews.parseCreate(JsonBody.readMap(exchange), personal, personId);
    var created = connectors.createPositioned(Actor.current().handle(), spec);
    return MessagingViews.at(
        ConnectorsViews.connectorResponse(201, created.value()), created.seq());
  }

  private ApiResponse updateConnector(
      HttpExchange exchange, Map<String, String> params, boolean personal) throws IOException {
    var personId = MessagingEndpoints.personId(fdes);
    var body = JsonBody.readMap(exchange);
    var expectedUpdatedAt = Preconditions.optionalExpectedUpdatedAt(body, exchange);
    var updated =
        connectors.updatePositioned(
            Actor.current().handle(),
            params.get("id"),
            personal,
            personId,
            ConnectorsViews.parseUpdate(body, expectedUpdatedAt));
    return MessagingViews.at(
        ConnectorsViews.connectorResponse(200, updated.value()), updated.seq());
  }

  private ApiResponse deleteConnector(Map<String, String> params, boolean personal) {
    var personId = MessagingEndpoints.personId(fdes);
    var deleted = connectors.deletePositioned(params.get("id"), personal, personId);
    revokeDeletedAsync(deleted.value());
    return MessagingViews.at(ApiResponse.noContent(), deleted.seq());
  }

  private ApiResponse testConnector(Map<String, String> params, boolean personal) {
    var personId = MessagingEndpoints.personId(fdes);
    var record = connectors.findForEndpoint(params.get("id"), personal, personId);
    var outcome = healthChecker.check(record);
    return MessagingViews.at(
        ConnectorsViews.healthCheckResponse(outcome, outcome.updated().value()),
        outcome.updated().seq());
  }

  private ApiResponse pluginCatalog(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    var orgAndChannel = connectors.listOrgAndVisibleChannelsPositioned(personId);
    var personal = connectors.listPersonalPositioned(personId);
    var configuredOAuth = oauthApps.listPositioned();
    var seq = Math.max(Math.max(orgAndChannel.seq(), personal.seq()), configuredOAuth.seq());
    return MessagingViews.at(
        ConnectorsViews.pluginCatalogResponse(
            orgAndChannel.value(), personal.value(), configuredOAuth.value()),
        seq);
  }

  private ApiResponse startOAuth(HttpExchange exchange, boolean personal) throws IOException {
    var personId = personal ? MessagingEndpoints.personId(fdes) : null;
    return oauthFlow.start(
        ConnectorsViews.parseOAuthStart(JsonBody.readMap(exchange), personal, personId));
  }

  private ApiResponse completeOAuth(HttpExchange exchange, boolean personal) throws IOException {
    var personId = personal ? MessagingEndpoints.personId(fdes) : null;
    return oauthFlow.completeNative(
        ConnectorsViews.parseOAuthComplete(JsonBody.readMap(exchange)), personal, personId);
  }

  private ApiResponse oauthCallback(HttpExchange exchange, Map<String, String> params) {
    return oauthFlow.callback(exchange);
  }

  private void revokeDeletedAsync(ConnectorRecord deleted) {
    oauthClient.evictLock(deleted.summary().id());
    if (deleted.summary().provider().isOAuth()) {
      var creds = connectors.decryptCredentials(deleted);
      var provider = deleted.summary().provider();
      Thread.ofVirtual()
          .name("sail-oauth-revoke")
          .start(() -> oauthClient.revokeQuietly(provider, creds));
    }
  }
}
