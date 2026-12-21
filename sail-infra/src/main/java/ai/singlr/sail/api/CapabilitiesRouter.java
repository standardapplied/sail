/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.SkillRegistryStore;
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
 * HTTP router for company skills ({@code /v1/skills*}), MCP integrations ({@code
 * /v1/integrations*}), and channel capability attachments ({@code
 * /v1/channels/{channel}/{skills,integrations}*}).
 */
public final class CapabilitiesRouter implements HttpHandler, RouteTable {

  private static final String CHANNEL = "/v1/channels/{channel}";

  @FunctionalInterface
  private interface Endpoint {
    ApiResponse run(HttpExchange exchange, Map<String, String> params) throws IOException;
  }

  private final FdeStore fdes;
  private final SkillRegistryStore skills;
  private final IntegrationStore integrations;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<Endpoint>> routes;

  public CapabilitiesRouter(
      FdeStore fdes,
      SkillRegistryStore skills,
      IntegrationStore integrations,
      ApiAuth auth,
      RateLimitGate rateLimits) {
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.skills = Objects.requireNonNull(skills, "skills");
    this.integrations = Objects.requireNonNull(integrations, "integrations");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    var skillEndpoints = new SkillsEndpoints(this.fdes, this.skills);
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
            new Route<>("POST", "/v1/integrations", Gate.PEOPLE, this::createIntegration),
            new Route<>("PUT", "/v1/integrations/{id}", Gate.PEOPLE, this::updateIntegration),
            new Route<>("DELETE", "/v1/integrations/{id}", Gate.PEOPLE, this::deleteIntegration),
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
                this::detachChannelSkill),
            new Route<>(
                "GET", CHANNEL + "/integrations", Gate.MEMBERSHIP, this::channelIntegrations),
            new Route<>(
                "PUT",
                CHANNEL + "/integrations/{integration}",
                Gate.MEMBERSHIP_WRITES,
                this::attachChannelIntegration),
            new Route<>(
                "DELETE",
                CHANNEL + "/integrations/{integration}",
                Gate.MEMBERSHIP_WRITES,
                this::detachChannelIntegration));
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
    } catch (MessagingRefusedException e) {
      throw new ApiException(ErrorCode.FORBIDDEN, e.getMessage());
    } catch (MessagingConflictException e) {
      throw new ApiException(ErrorCode.CONFLICT, e.getMessage());
    }
  }

  private ApiResponse listIntegrations(HttpExchange exchange, Map<String, String> params) {
    MessagingEndpoints.personId(fdes);
    var positioned = integrations.listPositioned();
    return MessagingViews.at(
        CapabilitiesViews.integrationsResponse(positioned.value()), positioned.seq());
  }

  private ApiResponse createIntegration(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var actorId = Actor.current().handle();
    var created =
        integrations.createPositioned(
            actorId, CapabilitiesViews.parseCreateIntegration(JsonBody.readMap(exchange)));
    return MessagingViews.at(
        CapabilitiesViews.integrationResponse(201, created.value()), created.seq());
  }

  private ApiResponse updateIntegration(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var actorId = Actor.current().handle();
    var updated =
        integrations.updatePositioned(
            actorId,
            params.get("id"),
            CapabilitiesViews.parseUpdateIntegration(JsonBody.readMap(exchange)));
    return MessagingViews.at(
        CapabilitiesViews.integrationResponse(200, updated.value()), updated.seq());
  }

  private ApiResponse deleteIntegration(HttpExchange exchange, Map<String, String> params) {
    var seq = integrations.deletePositioned(params.get("id"));
    return MessagingViews.at(ApiResponse.noContent(), seq);
  }

  private ApiResponse channelSkills(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    return CapabilitiesViews.channelSkillsResponse(
        skills.channelSkills(personId, params.get("channel")));
  }

  private ApiResponse attachChannelSkill(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    return CapabilitiesViews.channelSkillResponse(
        skills.attachToChannel(personId, params.get("channel"), params.get("skill")));
  }

  private ApiResponse detachChannelSkill(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    skills.detachFromChannel(personId, params.get("channel"), params.get("skill"));
    return ApiResponse.noContent();
  }

  private ApiResponse channelIntegrations(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    return CapabilitiesViews.channelIntegrationsResponse(
        integrations.channelIntegrations(personId, params.get("channel")));
  }

  private ApiResponse attachChannelIntegration(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var personId = MessagingEndpoints.personId(fdes);
    var override = CapabilitiesViews.parseChannelIntegrationOverride(JsonBody.readMap(exchange));
    return CapabilitiesViews.channelIntegrationResponse(
        integrations.attachToChannel(
            personId, params.get("channel"), params.get("integration"), override, isAdmin()));
  }

  private ApiResponse detachChannelIntegration(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    integrations.detachFromChannel(
        personId, params.get("channel"), params.get("integration"), isAdmin());
    return ApiResponse.noContent();
  }

  private static boolean isAdmin() {
    return Access.decide(Actor.current(), Action.MANAGE_PEOPLE, Resources.people())
        instanceof Decision.Allowed;
  }
}
