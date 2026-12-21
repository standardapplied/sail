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
import com.sun.net.httpserver.Headers;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Collections;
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
  private static final String COMPUTER_PLACE_SQL =
      "SELECT project, workspace FROM thread_computers WHERE thread_id = ?1";
  private static final int MAX_TRACKED_THREADS = 1024;

  private final MessagingRouter.Stores stores;
  private final MessagingRouter.Turns turns;
  private final DocumentBackend backend;
  private final PortalTokens tokens;
  private final PortalProxy proxy;
  private final RoleRule roles;
  private final String portalDomain;
  private final AuthSessionStore sessions;
  private final TokenStore apiTokens;
  private final Map<String, String> threadContainers =
      Collections.synchronizedMap(
          new LinkedHashMap<>(64, 0.75f, true) {
            @Override
            protected boolean removeEldestEntry(Map.Entry<String, String> eldest) {
              return size() > MAX_TRACKED_THREADS;
            }
          });

  PortalService(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      DocumentBackend backend,
      PortalTokens tokens,
      PortalProxy proxy,
      RoleRule roles) {
    this(stores, turns, backend, tokens, proxy, roles, null);
  }

  PortalService(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      DocumentBackend backend,
      PortalTokens tokens,
      PortalProxy proxy,
      RoleRule roles,
      String portalDomain) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turns = Objects.requireNonNull(turns, "turns");
    this.backend = Objects.requireNonNull(backend, "backend");
    this.tokens = Objects.requireNonNull(tokens, "tokens");
    this.proxy = Objects.requireNonNull(proxy, "proxy");
    this.roles = Objects.requireNonNull(roles, "roles");
    this.portalDomain = PortalSubdomain.normalizeDomain(portalDomain);
    this.sessions = new AuthSessionStore(stores.db());
    this.apiTokens = new TokenStore(stores.db());
  }

  PortalProxy proxy() {
    return proxy;
  }

  String portalDomain() {
    return portalDomain;
  }

  ApiResponse listPortals(
      String personId, HttpExchange exchange, Map<String, String> params, RateLimitGate rateLimits)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var threadId = params.get("thread");
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    var listening = queryPorts(running.container());
    var secure =
        PortalTokens.isSecureRequest(
            exchange.getRequestHeaders(), exchange.getRemoteAddress(), rateLimits.trustedProxies());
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
                  PortalSubdomain.subdomainUrl(portalDomain, threadId, port.port(), secure)
                      .ifPresent(sub -> entry.put("subdomain_url", sub));
                  return entry;
                })
            .toList();
    return MessagingViews.positioned(Map.of("portals", items), running.seq());
  }

  ApiResponse createSession(
      String personId, HttpExchange exchange, Map<String, String> params, RateLimitGate rateLimits)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    MessagingRequest.requireEmpty(JsonBody.readMap(exchange));
    var threadId = params.get("thread");
    var port = PortalPorts.parseAndValidate(params.get("port"));
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    var credentialHash = Secrets.hash(ApiAuth.credentialOf(exchange));
    var issued = tokens.mint(personId, threadId, port, credentialHash);
    var secure =
        PortalTokens.isSecureRequest(
            exchange.getRequestHeaders(), exchange.getRemoteAddress(), rateLimits.trustedProxies());
    var body = new LinkedHashMap<String, Object>();
    body.put("url", PortalLocations.portalPrefix(threadId, port) + "/");
    PortalSubdomain.subdomainUrl(portalDomain, threadId, port, secure)
        .ifPresent(sub -> body.put("subdomain_url", sub));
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
    threadContainers.put(threadId, running.container());
    proxy.proxy(exchange, threadId, port, running.container());
  }

  /**
   * Authenticates a raw TCP request on {@link PortalTcpDoor} via Bearer token (session or API
   * token) or {@code sail_portal} HMAC cookie with live credential revocation checking.
   */
  String authenticateRaw(Headers headers, String threadId, int port, Gate gate) {
    var authHeaders = headers.get("Authorization");
    if (authHeaders != null && !authHeaders.isEmpty()) {
      if (authHeaders.size() > 1) {
        throw new ApiException(ErrorCode.INVALID_BEARER_TOKEN, "Duplicate Authorization header.");
      }
      var auth = authenticateBearerRaw(authHeaders.getFirst(), gate);
      return auth.personId();
    }
    var cookie =
        PortalTokens.extractCookie(headers.get("Cookie"))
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
    return claims.personId();
  }

  /** Mints a host-only portal cookie on a wildcard subdomain using a primary Bearer credential. */
  PortalTokens.Issued mintSubdomainSession(Headers headers, String threadId, int port) {
    var authHeaders = headers.get("Authorization");
    if (authHeaders == null || authHeaders.isEmpty()) {
      throw new ApiException(
          ErrorCode.MISSING_BEARER_TOKEN,
          "Subdomain portal session creation requires a Bearer token.");
    }
    if (authHeaders.size() > 1) {
      throw new ApiException(ErrorCode.INVALID_BEARER_TOKEN, "Duplicate Authorization header.");
    }
    var caller = authenticateBearerRaw(authHeaders.getFirst(), Gate.MEMBERSHIP_WRITES);
    PortalsAndDocs.requireRunning(
        stores, turns, caller.personId(), threadId, NOT_OWNER, NOT_RUNNING);
    return tokens.mint(caller.personId(), threadId, port, Secrets.hash(caller.credential()));
  }

  String requireRunningContainer(String personId, String threadId) {
    var container =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING)
            .container();
    threadContainers.put(threadId, container);
    return container;
  }

  void evictThread(String threadId) {
    var remembered = threadContainers.remove(threadId);
    if (remembered != null) {
      proxy.pool().evictContainer(remembered);
    }
    var current =
        stores
            .db()
            .read(
                () ->
                    stores
                        .db()
                        .queryOne(
                            COMPUTER_PLACE_SQL,
                            row -> PortalsAndDocs.containerName(row.text(0), row.text(1)),
                            threadId));
    current.ifPresent(proxy.pool()::evictContainer);
  }

  private record RawCaller(String personId, String credential) {}

  private RawCaller authenticateBearerRaw(String authHeader, Gate gate) {
    if (!authHeader.startsWith("Bearer ")) {
      throw new ApiException(ErrorCode.INVALID_BEARER_TOKEN, "Expected Bearer token.");
    }
    var credential = authHeader.substring("Bearer ".length()).strip();
    if (credential.startsWith(SessionAwareAuth.SESSION_PREFIX)) {
      var session =
          roles
              .session(sessions, credential, Actor.Lane.API)
              .orElseThrow(SessionAwareAuth::invalid);
      var actor = session.principal().orElseThrow(SessionAwareAuth::invalid);
      gate.admit(actor);
      return new RawCaller(session.fde().id(), credential);
    }
    var tokenInfo =
        apiTokens
            .validate(credential)
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.INVALID_BEARER_TOKEN, "Bearer token is invalid or expired."));
    var actor =
        roles
            .principal(TokenAuth.credential(tokenInfo))
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.INVALID_BEARER_TOKEN, "Bearer token is invalid or expired."));
    gate.admit(actor);
    var personId = Actor.call(actor, () -> MessagingEndpoints.personId(stores.fdes()));
    return new RawCaller(personId, credential);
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
