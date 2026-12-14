/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.PortalPorts;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;

/**
 * Owner-only Native Portals API: auto-detects listening ports in a thread's running container,
 * mints 15-minute HMAC-signed portal session cookies, and proxies authenticated HTTP requests into
 * the container's loopback namespace with zero admin bypass.
 */
final class PortalService {

  static final String NOT_OWNER = "Only this thread's owner may access its portals.";
  static final String NOT_RUNNING = "This thread's computer is not running.";

  private final MessagingRouter.Stores stores;
  private final MessagingRouter.Turns turns;
  private final DocumentBackend backend;
  private final PortalTokens tokens;
  private final PortalProxy proxy;
  private final RoleRule roles;
  private final AuthSessionStore sessions;
  private final TokenStore apiTokens;

  PortalService(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      DocumentBackend backend,
      PortalTokens tokens,
      PortalProxy proxy,
      RoleRule roles) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turns = Objects.requireNonNull(turns, "turns");
    this.backend = Objects.requireNonNull(backend, "backend");
    this.tokens = Objects.requireNonNull(tokens, "tokens");
    this.proxy = Objects.requireNonNull(proxy, "proxy");
    this.roles = Objects.requireNonNull(roles, "roles");
    this.sessions = new AuthSessionStore(stores.db());
    this.apiTokens = new TokenStore(stores.db());
  }

  ApiResponse listPortals(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var threadId = params.get("thread");
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    var listening = queryPorts(running.container());
    var items =
        listening.stream()
            .map(
                port -> {
                  var entry = new LinkedHashMap<String, Object>();
                  entry.put("port", port.port());
                  if (port.process() != null) {
                    entry.put("process", port.process());
                  }
                  entry.put("url", PortalLocations.portalPrefix(threadId, port.port()) + "/");
                  return entry;
                })
            .toList();
    return MessagingViews.positioned(Map.of("portals", items), running.seq());
  }

  ApiResponse createSession(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    var threadId = params.get("thread");
    var port = PortalPorts.parseAndValidate(params.get("port"));
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    var credentialHash = Secrets.hash(ApiAuth.credentialOf(exchange));
    var issued = tokens.mint(personId, threadId, port, credentialHash);
    var secure = PortalTokens.isSecureRequest(exchange.getRequestHeaders());
    var body = new LinkedHashMap<String, Object>();
    body.put("url", PortalLocations.portalPrefix(threadId, port) + "/");
    body.put("cookie_name", PortalTokens.COOKIE_NAME);
    body.put("cookie_value", issued.token());
    body.put("expires_at", DateTimeUtils.format(issued.expiresAt()));
    return MessagingViews.positioned(body, running.seq())
        .withHeader(
            "Set-Cookie", PortalTokens.setCookieHeader(threadId, port, issued.token(), secure));
  }

  String authenticateProxyCaller(
      HttpExchange exchange, Map<String, String> params, ApiAuth auth, Gate gate) {
    var threadId = params.get("thread");
    var port = PortalPorts.parseAndValidate(params.get("port"));
    if (exchange.getRequestHeaders().getFirst("Authorization") != null) {
      auth.require(exchange);
      var actor = ApiAuth.actorOf(exchange);
      gate.admit(actor);
      return Actor.call(actor, () -> MessagingEndpoints.personId(stores.fdes()));
    }
    var cookie =
        PortalTokens.extractCookie(exchange.getRequestHeaders().get("Cookie"))
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.MISSING_BEARER_TOKEN,
                        "Missing bearer token or portal session cookie."));
    var claims =
        tokens
            .verify(cookie, threadId, port)
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.AUTHENTICATION_FAILED,
                        "Portal session cookie is invalid or expired."));
    var actor =
        resolveActiveActor(claims.credentialHash(), claims.personId())
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.AUTHENTICATION_FAILED,
                        "Portal session credential is no longer active."));
    gate.admit(actor);
    exchange.setAttribute("token.name", actor.handle());
    return claims.personId();
  }

  void proxyAuthorized(HttpExchange exchange, String personId, Map<String, String> params)
      throws IOException {
    var threadId = params.get("thread");
    var port = PortalPorts.parseAndValidate(params.get("port"));
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    proxy.proxy(exchange, threadId, port, running.container());
  }

  private Optional<Actor> resolveActiveActor(String credentialHash, String expectedPersonId) {
    var session = roles.session(sessions.validateHash(credentialHash), Actor.Lane.API);
    if (session.isPresent()) {
      if (!session.get().fde().id().equals(expectedPersonId)) {
        return Optional.empty();
      }
      return session.get().principal();
    }
    var token = apiTokens.validateHash(credentialHash);
    if (token.isEmpty()) {
      return Optional.empty();
    }
    var actor = roles.principal(TokenAuth.credential(token.get()));
    if (actor.isEmpty() || actor.get().handle() == null) {
      return Optional.empty();
    }
    var matches =
        stores
            .fdes()
            .byHandle(actor.get().handle())
            .map(FdeStore.Fde::id)
            .filter(expectedPersonId::equals)
            .isPresent();
    return matches ? actor : Optional.empty();
  }

  private List<DocumentBackend.ListeningPort> queryPorts(String container) {
    try {
      return backend.listListeningPorts(container);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Failed to inspect container ports.", e);
    } catch (IOException | TimeoutException e) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Failed to inspect container ports.", e);
    }
  }
}
