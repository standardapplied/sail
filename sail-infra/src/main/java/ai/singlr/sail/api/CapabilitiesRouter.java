/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.PreconditionConflictException;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * HTTP router for company and personal skills ({@code /v1/skills*}, {@code /v1/me/skills*}),
 * channel skill attachments ({@code /v1/channels/{channel}/skills*}), and the read-only empty-list
 * compatibility shim on {@code GET /v1/integrations}.
 */
public final class CapabilitiesRouter implements HttpHandler, RouteTable {

  private static final String CHANNEL = "/v1/channels/{channel}";

  @FunctionalInterface
  private interface Endpoint {
    ApiResponse run(HttpExchange exchange, Map<String, String> params) throws IOException;
  }

  private final FdeStore fdes;
  private final SkillRegistryStore skills;
  private final Sqlite db;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<Endpoint>> routes;

  public CapabilitiesRouter(
      FdeStore fdes, SkillRegistryStore skills, Sqlite db, ApiAuth auth, RateLimitGate rateLimits) {
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.skills = Objects.requireNonNull(skills, "skills");
    this.db = Objects.requireNonNull(db, "db");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    var skillEndpoints = new SkillsEndpoints(this.fdes, this.skills, this.db);
    this.routes =
        List.of(
            new Route<>(
                "GET", "/v1/skills", Gate.MEMBERSHIP, (ex, p) -> skillEndpoints.list(ex, false)),
            new Route<>(
                "GET",
                "/v1/skills/{id}",
                Gate.MEMBERSHIP,
                (ex, p) -> skillEndpoints.get(ex, p, false)),
            new Route<>(
                "GET", "/v1/skills/{id}/channels", Gate.MEMBERSHIP, skillEndpoints::channels),
            new Route<>(
                "POST", "/v1/skills", Gate.PEOPLE, (ex, p) -> skillEndpoints.create(ex, false)),
            new Route<>(
                "PUT",
                "/v1/skills/{id}",
                Gate.PEOPLE,
                (ex, p) -> skillEndpoints.update(ex, p, false)),
            new Route<>(
                "DELETE",
                "/v1/skills/{id}",
                Gate.PEOPLE,
                (ex, p) -> skillEndpoints.delete(ex, p, false)),
            new Route<>(
                "GET",
                "/v1/skills/{id}/versions",
                Gate.MEMBERSHIP,
                (ex, p) -> skillEndpoints.versions(ex, p, false)),
            new Route<>(
                "POST",
                "/v1/skills/{id}/versions/{version}:rollback",
                Gate.PEOPLE,
                (ex, p) -> skillEndpoints.rollback(ex, p, false)),
            new Route<>(
                "GET", "/v1/me/skills", Gate.MEMBERSHIP, (ex, p) -> skillEndpoints.list(ex, true)),
            new Route<>(
                "GET",
                "/v1/me/skills/{id}",
                Gate.MEMBERSHIP,
                (ex, p) -> skillEndpoints.get(ex, p, true)),
            new Route<>(
                "POST",
                "/v1/me/skills",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> skillEndpoints.create(ex, true)),
            new Route<>(
                "PUT",
                "/v1/me/skills/{id}",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> skillEndpoints.update(ex, p, true)),
            new Route<>(
                "DELETE",
                "/v1/me/skills/{id}",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> skillEndpoints.delete(ex, p, true)),
            new Route<>(
                "GET",
                "/v1/me/skills/{id}/versions",
                Gate.MEMBERSHIP,
                (ex, p) -> skillEndpoints.versions(ex, p, true)),
            new Route<>(
                "POST",
                "/v1/me/skills/{id}/versions/{version}:rollback",
                Gate.MEMBERSHIP_WRITES,
                (ex, p) -> skillEndpoints.rollback(ex, p, true)),
            new Route<>("GET", "/v1/integrations", Gate.MEMBERSHIP, this::listIntegrations),
            new Route<>("GET", CHANNEL + "/skills", Gate.MEMBERSHIP, this::channelSkills),
            new Route<>(
                "PUT",
                CHANNEL + "/skills/{skill}",
                Gate.MEMBERSHIP_WRITES,
                this::attachChannelSkill),
            new Route<>(
                "DELETE",
                CHANNEL + "/skills/{skill}",
                Gate.MEMBERSHIP_WRITES,
                this::detachChannelSkill));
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
   * {@code null} when no capability route matches the path.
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
    auth.require(exchange);
    rateLimits.require(exchange);
    var response = tryDispatchAuthenticated(exchange);
    if (response == null) {
      throw ApiRouter.notFound();
    }
    return response;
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
      if (e.field() != null) {
        throw ApiException.field(ErrorCode.CONFLICT, e.getMessage(), e.field(), e.getMessage(), e);
      }
      throw new ApiException(ErrorCode.CONFLICT, e.getMessage());
    }
  }

  private ApiResponse listIntegrations(HttpExchange exchange, Map<String, String> params) {
    MessagingEndpoints.personId(fdes);
    return MessagingViews.at(
        CapabilitiesViews.emptyIntegrationsResponse(), db.read(() -> StreamLog.position(db)));
  }

  private ApiResponse channelSkills(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    var listed = skills.channelSkillsPositioned(personId, params.get("channel"));
    return MessagingViews.at(CapabilitiesViews.channelSkillsResponse(listed.value()), listed.seq());
  }

  private ApiResponse attachChannelSkill(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    var attached = skills.attachToChannel(personId, params.get("channel"), params.get("skill"));
    return MessagingViews.at(
        CapabilitiesViews.channelSkillResponse(attached.value()), attached.seq());
  }

  private ApiResponse detachChannelSkill(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    var seq = skills.detachFromChannel(personId, params.get("channel"), params.get("skill"));
    return MessagingViews.at(ApiResponse.noContent(), seq);
  }
}
