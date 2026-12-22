/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.DeviceStore;
import ai.singlr.sail.store.FdeStore;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP router for per-person push notification device registrations ({@code PUT} and {@code DELETE}
 * {@code /v1/me/devices/{device_id}}). Mounted beside {@link MessagingRouter} on {@code
 * /v1/me/devices}.
 */
final class DevicesRouter implements HttpHandler, RouteTable {

  private static final String PUT = "PUT";
  private static final String DELETE = "DELETE";
  private static final String PATH = "/v1/me/devices/{device_id}";
  private static final Set<String> PUT_FIELDS = Set.of("platform", "token", "environment", "app");

  private final DeviceStore devices;
  private final FdeStore fdes;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final String allowedApp;
  private final List<Route<MessagingEndpoints.Endpoint>> routes;

  DevicesRouter(
      DeviceStore devices,
      FdeStore fdes,
      ApiAuth auth,
      RateLimitGate rateLimits,
      String allowedApp) {
    this.devices = Objects.requireNonNull(devices, "devices");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.allowedApp = allowedApp;
    this.routes =
        List.of(
            new Route<>(PUT, PATH, Gate.MEMBERSHIP_WRITES, this::register),
            new Route<>(DELETE, PATH, Gate.MEMBERSHIP_WRITES, this::unregister));
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    ApiExchange.handle(exchange, () -> route(exchange));
  }

  private ApiResponse route(HttpExchange exchange) throws IOException {
    auth.require(exchange);
    rateLimits.require(exchange);
    var path = ApiRouter.canonical(exchange.getRequestURI());
    return switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
      case Served.NotFound<MessagingEndpoints.Endpoint> ignored -> throw ApiRouter.notFound();
      case Served.MethodNotAllowed<MessagingEndpoints.Endpoint> ignored ->
          throw ApiRouter.methodNotAllowed();
      case Served.Match<MessagingEndpoints.Endpoint>(var matched, var params) -> {
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              matched.gate().admit(actor);
              var personId = MessagingEndpoints.personId(fdes);
              return matched.handler().run(personId, exchange, params);
            });
      }
    };
  }

  private ApiResponse register(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, PUT_FIELDS);
    var app = str(body, "app");
    if (allowedApp != null && !allowedApp.equals(app == null ? null : app.strip())) {
      throw new IllegalArgumentException(
          "app must match the server's configured APNs topic '" + allowedApp + "'.");
    }
    var credentialHash = Secrets.hash(ApiAuth.credentialOf(exchange));
    var saved =
        devices.upsert(
            personId,
            params.get("device_id"),
            str(body, "platform"),
            str(body, "token"),
            str(body, "environment"),
            app,
            credentialHash);
    var view = new LinkedHashMap<String, Object>();
    view.put("device_id", saved.deviceId());
    view.put("platform", saved.platform());
    view.put("environment", saved.environment());
    view.put("app", saved.app());
    view.put("updated_at", DateTimeUtils.format(saved.updatedAt()));
    return ApiResponse.ok(Map.of("device", view));
  }

  private ApiResponse unregister(
      String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    devices.delete(personId, params.get("device_id"));
    return ApiResponse.noContent();
  }

  private static String str(Map<String, Object> body, String field) {
    return body.get(field) instanceof String value ? value : null;
  }
}
