/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineSummaries;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TemplateViews;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * Single-round-trip read endpoint {@code GET /v1/channels/{channel}/setup} combining a channel's
 * assigned template, environment, home-channel company agents, channel-attached skills,
 * auto-attached company skills, and channel connectors in one consistent SQLite read snapshot under
 * one {@code Seq} cursor (AE7).
 */
final class ChannelSetupEndpoints implements RouteTable {

  @FunctionalInterface
  private interface Endpoint {
    ApiResponse run(HttpExchange exchange, Map<String, String> params) throws IOException;
  }

  private final MessagingRouter.Stores stores;
  private final Environments environments;
  private final SkillRegistryStore skills;
  private final ConnectorStore connectors;
  private final List<Route<Endpoint>> routes;

  ChannelSetupEndpoints(
      MessagingRouter.Stores stores,
      Environments environments,
      SkillRegistryStore skills,
      ConnectorStore connectors) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.environments = Objects.requireNonNull(environments, "environments");
    this.skills = Objects.requireNonNull(skills, "skills");
    this.connectors = Objects.requireNonNull(connectors, "connectors");
    this.routes =
        List.of(new Route<>("GET", "/v1/channels/{channel}/setup", Gate.MEMBERSHIP, this::setup));
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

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

  private ApiResponse invoke(Endpoint endpoint, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    try {
      return endpoint.run(exchange, params);
    } catch (MessagingNotFoundException e) {
      throw new ApiException(ErrorCode.NOT_FOUND, e.getMessage());
    }
  }

  private ApiResponse setup(HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var personId = MessagingEndpoints.personId(stores.fdes());
    var channelId = params.get("channel");
    var snap =
        environments.withFacts(
            facts ->
                stores
                    .db()
                    .read(
                        () -> {
                          var seq = StreamLog.position(stores.db());
                          var env = stores.environments().read(personId, channelId, facts).value();
                          var templateSlug =
                              TemplateViews.templateSlugForChannel(stores.db(), channelId);
                          var agents =
                              RoutineSummaries.listForChannel(
                                      stores.db(), personId, channelId, stores.clock().instant())
                                  .value();
                          var channelSkills =
                              skills.channelSkillsPositioned(personId, channelId).value();
                          var autoAttached =
                              skills.listPositioned().value().stream()
                                  .filter(Skill::autoAttach)
                                  .toList();
                          var channelConnectors =
                              connectors.listChannelPositioned(personId, channelId).value();
                          var body = new LinkedHashMap<String, Object>();
                          body.put("channel_id", channelId);
                          templateSlug.ifPresent(slug -> body.put("template", slug));
                          body.put("environment", env);
                          body.put(
                              "agents", agents.stream().map(RoutinesViews::summaryMap).toList());
                          body.put(
                              "skills",
                              channelSkills.stream()
                                  .map(CapabilitiesViews::channelSkillMap)
                                  .toList());
                          body.put(
                              "auto_attached_skills",
                              autoAttached.stream().map(CapabilitiesViews::skillMap).toList());
                          body.put(
                              "connectors",
                              channelConnectors.stream()
                                  .map(ConnectorsViews::connectorMap)
                                  .toList());
                          return new Positioned<>(body, seq);
                        }));
    return MessagingViews.positioned(snap.value(), snap.seq());
  }
}
