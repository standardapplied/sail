/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.RunnerStore;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * HTTP router for unified runners: {@code GET /v1/runners}, {@code POST /v1/runners/enroll} and
 * {@code DELETE /v1/runners/{id}}. Enforces strict owner-only isolation for {@code personal_mac}
 * runners (invisible and {@code 404} on delete even to admins) and admin-only management for {@code
 * cloud_incus} runners ({@code 403} for non-admins).
 */
public final class RunnerRouter implements HttpHandler, RouteTable {

  /** Hook allowing {@link RunnerRouter} to drop live tunnel sessions and advertise connect URLs. */
  public interface Tunnel {
    void disconnect(String runnerId);

    Optional<String> connectUrl();

    static Tunnel none() {
      return new Tunnel() {
        @Override
        public void disconnect(String runnerId) {}

        @Override
        public Optional<String> connectUrl() {
          return Optional.empty();
        }
      };
    }
  }

  /** Control-plane local compute host surfaced in {@code GET /v1/runners} when available. */
  public interface LocalHost {
    Optional<Map<String, Object>> describe(int activeComputers);

    static LocalHost none() {
      return ignored -> Optional.empty();
    }
  }

  private final RunnerStore runners;
  private final FdeStore fdes;
  private final Tunnel tunnel;
  private final LocalHost localHost;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<MessagingEndpoints.Endpoint>> routes;

  public RunnerRouter(
      RunnerStore runners,
      FdeStore fdes,
      Tunnel tunnel,
      LocalHost localHost,
      ApiAuth auth,
      RateLimitGate rateLimits) {
    this.runners = Objects.requireNonNull(runners, "runners");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.tunnel = Objects.requireNonNull(tunnel, "tunnel");
    this.localHost = Objects.requireNonNull(localHost, "localHost");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.routes =
        List.of(
            new Route<>("GET", "/v1/runners", Gate.MEMBERSHIP, this::list),
            new Route<>("POST", "/v1/runners/enroll", Gate.MEMBERSHIP_WRITES, this::enroll),
            new Route<>("DELETE", "/v1/runners/{id}", Gate.MEMBERSHIP_WRITES, this::revoke));
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    ApiExchange.handle(exchange, () -> route(exchange));
  }

  private ApiResponse route(HttpExchange exchange) throws Exception {
    auth.require(exchange);
    rateLimits.require(exchange);
    var path = ApiRouter.canonical(exchange.getRequestURI());
    return switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
      case Served.NotFound<MessagingEndpoints.Endpoint> none -> throw ApiRouter.notFound();
      case Served.MethodNotAllowed<MessagingEndpoints.Endpoint> wrong ->
          throw ApiRouter.methodNotAllowed();
      case Served.Match<MessagingEndpoints.Endpoint>(var route, var params) -> {
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              route.gate().admit(actor);
              var personId = MessagingEndpoints.personId(fdes);
              return route.handler().run(personId, exchange, params);
            });
      }
    };
  }

  private ApiResponse list(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var visible = runners.listVisible(personId);
    var items = new java.util.ArrayList<Map<String, Object>>();
    localHost.describe(runners.countActiveLocalComputers()).ifPresent(items::add);
    visible.value().stream().map(RunnerStore.Runner::toObject).forEach(items::add);
    return MessagingViews.positioned(Map.of("runners", List.copyOf(items)), visible.seq());
  }

  private ApiResponse enroll(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    var name = requireString(body, "name");
    var rawKind = requireString(body, "kind");
    var kind =
        RunnerStore.Kind.of(rawKind)
            .orElseThrow(
                () ->
                    FieldsRefused.of(
                        "kind",
                        "Invalid runner kind '"
                            + rawKind
                            + "': expected personal_mac or cloud_incus.",
                        "Choose 'personal_mac' or 'cloud_incus'."));
    var maxComputers = optionalInt(body, "max_computers");
    String ownerId;
    if (kind == RunnerStore.Kind.CLOUD_INCUS) {
      Gate.PEOPLE.admit(Actor.current());
      ownerId = null;
    } else {
      ownerId = personId;
    }
    var enrolled = runners.enroll(name, kind, ownerId, maxComputers, personId);
    var payload = new LinkedHashMap<String, Object>();
    payload.put("runner", enrolled.value().runner().toObject());
    payload.put("runner_token", enrolled.value().token());
    tunnel
        .connectUrl()
        .ifPresent(
            url -> {
              payload.put("connect_url", url);
              payload.put("connect_command", connectCommand(url, enrolled.value().token(), kind));
            });
    return MessagingViews.at(ApiResponse.created(payload), enrolled.seq());
  }

  private static String connectCommand(String url, String token, RunnerStore.Kind kind) {
    var command =
        kind == RunnerStore.Kind.CLOUD_INCUS
            ? Remedy.client("runner connect", "--url", shellQuote(url), "--kind", "cloud_incus")
            : Remedy.client("runner connect", "--url", shellQuote(url));
    return Remedy.of("SAIL_RUNNER_TOKEN=", shellQuote(token), " ", command).plain();
  }

  private static String shellQuote(String value) {
    return "'" + value.replace("'", "'\\''") + "'";
  }

  private ApiResponse revoke(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var id = params.get("id");
    var existing = runners.findById(id).orElseThrow(RunnerRouter::notFound);
    if (existing.isPersonalMac()) {
      if (!existing.ownerId().equals(personId)) {
        throw notFound();
      }
    } else {
      Gate.PEOPLE.admit(Actor.current());
    }
    var revoked = runners.revoke(id).orElseThrow(RunnerRouter::notFound);
    tunnel.disconnect(id);
    return MessagingViews.at(ApiResponse.noContent(), revoked.seq());
  }

  private static ApiException notFound() {
    return new ApiException(ErrorCode.NOT_FOUND, "Runner not found.");
  }

  private static String requireString(Map<String, Object> body, String field) {
    if (!(body.get(field) instanceof String value) || value.isBlank()) {
      throw FieldsRefused.of(
          field, "Field '" + field + "' is required.", "Enter a value for " + field + ".");
    }
    return value.strip();
  }

  private static Integer optionalInt(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return null;
    }
    if (raw instanceof Number number) {
      var value = number.doubleValue();
      if (Double.isFinite(value)
          && value == Math.rint(value)
          && value >= Integer.MIN_VALUE
          && value <= Integer.MAX_VALUE) {
        return (int) value;
      }
    }
    throw FieldsRefused.of(
        field,
        "Field '" + field + "' must be an integer.",
        "Enter a whole number for " + field + ".");
  }
}
