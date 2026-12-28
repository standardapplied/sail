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
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineSummaries;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.PreconditionConflictException;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * HTTP router for company routines ({@code /v1/routines*}), attached multi-triggers ({@code
 * /v1/routines/{id}/triggers*}), and webhook triggers ({@code POST /v1/webhooks/routines/{id}} and
 * {@code POST /v1/webhooks/triggers/{triggerId}}).
 */
public final class RoutinesRouter implements HttpHandler, RouteTable {

  static final String WEBHOOK_SECRET_HEADER = "X-Sail-Webhook-Secret";
  static final int MAX_WEBHOOK_BYTES = 64 * 1024;
  private static final int DEFAULT_RUNS_LIMIT = 50;
  private static final java.util.Set<String> GRANT_DELETE_QUERY = java.util.Set.of("channel_id");
  private static final java.util.Set<String> RUNS_QUERY = java.util.Set.of("before", "limit");

  @FunctionalInterface
  private interface Endpoint {
    ApiResponse run(HttpExchange exchange, Map<String, String> params) throws IOException;
  }

  private final Sqlite db;
  private final FdeStore fdes;
  private final RoutineStore routines;
  private final RoutineTriggerStore triggers;
  private final RoutineGrantStore grants;
  private final RoutineRunner runner;
  private final InstantSource clock;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final RateLimiter webhookLimiter;
  private final List<Route<Endpoint>> routes;

  public RoutinesRouter(
      Sqlite db,
      FdeStore fdes,
      RoutineStore routines,
      RoutineTriggerStore triggers,
      RoutineGrantStore grants,
      RoutineRunner runner,
      InstantSource clock,
      ApiAuth auth,
      RateLimitGate rateLimits,
      RateLimiter webhookLimiter) {
    this.db = Objects.requireNonNull(db, "db");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.routines = Objects.requireNonNull(routines, "routines");
    this.triggers = Objects.requireNonNull(triggers, "triggers");
    this.grants = Objects.requireNonNull(grants, "grants");
    this.runner = Objects.requireNonNull(runner, "runner");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.webhookLimiter = Objects.requireNonNull(webhookLimiter, "webhookLimiter");
    this.routes =
        List.of(
            new Route<>("GET", "/v1/routines", Gate.MEMBERSHIP, this::list),
            new Route<>("POST", "/v1/routines", Gate.MEMBERSHIP_WRITES, this::create),
            new Route<>("POST", "/v1/routines/{id}:run", Gate.MEMBERSHIP_WRITES, this::runNow),
            new Route<>("POST", "/v1/routines/{id}:resume", Gate.MEMBERSHIP_WRITES, this::resume),
            new Route<>("GET", "/v1/routines/{id}/runs", Gate.MEMBERSHIP, this::runs),
            new Route<>("GET", "/v1/routines/{id}/grants", Gate.MEMBERSHIP, this::listGrants),
            new Route<>(
                "POST", "/v1/routines/{id}/grants", Gate.MEMBERSHIP_WRITES, this::createGrant),
            new Route<>(
                "DELETE",
                "/v1/routines/{id}/grants/{grantId}",
                Gate.MEMBERSHIP_WRITES,
                this::deleteGrant),
            new Route<>(
                "DELETE", "/v1/routines/{id}/grants", Gate.MEMBERSHIP_WRITES, this::deleteGrants),
            new Route<>("GET", "/v1/routines/{id}/triggers", Gate.MEMBERSHIP, this::listTriggers),
            new Route<>(
                "POST", "/v1/routines/{id}/triggers", Gate.MEMBERSHIP_WRITES, this::createTrigger),
            new Route<>(
                "PUT",
                "/v1/routines/{id}/triggers/{triggerId}",
                Gate.MEMBERSHIP_WRITES,
                this::updateTrigger),
            new Route<>(
                "DELETE",
                "/v1/routines/{id}/triggers/{triggerId}",
                Gate.MEMBERSHIP_WRITES,
                this::deleteTrigger),
            new Route<>("PUT", "/v1/routines/{id}", Gate.MEMBERSHIP_WRITES, this::update),
            new Route<>("GET", "/v1/routines/{id}", Gate.MEMBERSHIP, this::get),
            new Route<>("DELETE", "/v1/routines/{id}", Gate.MEMBERSHIP_WRITES, this::delete),
            new Route<>(
                "POST",
                "/v1/webhooks/routines/{id}",
                Gate.unauthenticated("routine webhook secret"),
                this::webhook),
            new Route<>(
                "POST",
                "/v1/webhooks/triggers/{triggerId}",
                Gate.unauthenticated("routine trigger webhook secret"),
                this::triggerWebhook));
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
    var path = ApiRouter.canonical(exchange.getRequestURI());
    var served = RouteTable.serve(routes, exchange.getRequestMethod(), path);
    if (served instanceof Served.Match<Endpoint>(var matched, var params)
        && matched.gate() instanceof Gate.Unauthenticated) {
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
    } catch (MessagingRefusedException e) {
      throw new ApiException(ErrorCode.FORBIDDEN, e.getMessage());
    } catch (PreconditionConflictException e) {
      return Preconditions.conflictResponse(e);
    } catch (MessagingConflictException e) {
      if (e.field() != null) {
        throw ApiException.field(ErrorCode.CONFLICT, e.getMessage(), e.field(), e.getMessage(), e);
      }
      throw new ApiException(ErrorCode.CONFLICT, e.getMessage());
    }
  }

  private static boolean isAdmin() {
    return Access.decide(Actor.current(), Action.MANAGE_PEOPLE, Resources.people())
        instanceof Decision.Allowed;
  }

  private ApiResponse list(HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(
        ApiExchange.query(exchange.getRequestURI()), java.util.Set.of());
    var positioned =
        RoutineSummaries.listForPerson(db, MessagingEndpoints.personId(fdes), clock.instant());
    return MessagingViews.at(
        RoutinesViews.listSummaryResponse(positioned.value()), positioned.seq());
  }

  private ApiResponse get(HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(
        ApiExchange.query(exchange.getRequestURI()), java.util.Set.of());
    var positioned =
        RoutineSummaries.findForPerson(
            db, MessagingEndpoints.personId(fdes), params.get("id"), clock.instant());
    return MessagingViews.at(RoutinesViews.summaryResponse(positioned.value()), positioned.seq());
  }

  private ApiResponse create(HttpExchange exchange, Map<String, String> params) throws IOException {
    var personId = MessagingEndpoints.personId(fdes);
    var spec = RoutinesViews.parseCreate(JsonBody.readMap(exchange));
    var created = routines.create(personId, spec, isAdmin());
    return MessagingViews.at(RoutinesViews.createdResponse(created.value()), created.seq());
  }

  private ApiResponse update(HttpExchange exchange, Map<String, String> params) throws IOException {
    var personId = MessagingEndpoints.personId(fdes);
    var body = JsonBody.readMap(exchange);
    var expectedUpdatedAt = Preconditions.optionalExpectedUpdatedAt(body, exchange);
    var spec = RoutinesViews.parseUpdate(body, expectedUpdatedAt);
    var updated = routines.update(personId, params.get("id"), spec, isAdmin());
    return MessagingViews.at(RoutinesViews.routineResponse(updated.value()), updated.seq());
  }

  private ApiResponse delete(HttpExchange exchange, Map<String, String> params) {
    var seq = routines.delete(MessagingEndpoints.personId(fdes), params.get("id"), isAdmin());
    return MessagingViews.at(ApiResponse.noContent(), seq);
  }

  private ApiResponse runNow(HttpExchange exchange, Map<String, String> params) {
    var personId = MessagingEndpoints.personId(fdes);
    var claimed =
        routines
            .claimManual(personId, params.get("id"), isAdmin(), clock.instant())
            .orElseThrow(
                () -> new MessagingConflictException("Routine already has an active run."));
    var threadId = runner.execute(claimed, null);
    var snapshot =
        db.read(
            () ->
                new ai.singlr.sail.store.Positioned<>(
                    routines.findRunById(claimed.run().id()).orElse(claimed.run()),
                    StreamLog.position(db)));
    return MessagingViews.at(RoutinesViews.runResponse(snapshot.value(), threadId), snapshot.seq());
  }

  private ApiResponse runs(HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, RUNS_QUERY);
    var limit = MessagingRequest.limit(query);
    var before = query.get("before");
    var positioned =
        RoutineSummaries.listRunsPageForPerson(
            db,
            MessagingEndpoints.personId(fdes),
            params.get("id"),
            before,
            limit == null ? DEFAULT_RUNS_LIMIT : limit);
    return MessagingViews.at(RoutinesViews.runsResponse(positioned.value()), positioned.seq());
  }

  private ApiResponse resume(HttpExchange exchange, Map<String, String> params) {
    var updated = routines.resume(MessagingEndpoints.personId(fdes), params.get("id"), isAdmin());
    return MessagingViews.at(RoutinesViews.routineResponse(updated.value()), updated.seq());
  }

  private ApiResponse listGrants(HttpExchange exchange, Map<String, String> params) {
    var listed = grants.listForPerson(MessagingEndpoints.personId(fdes), params.get("id"));
    return MessagingViews.at(RoutineGrantViews.listResponse(listed.value()), listed.seq());
  }

  private ApiResponse createGrant(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(
        ApiExchange.query(exchange.getRequestURI()), java.util.Set.of());
    var spec = RoutineGrantViews.parseCreate(JsonBody.readMap(exchange));
    var created =
        grants.createForPerson(
            MessagingEndpoints.personId(fdes),
            params.get("id"),
            spec.channelId(),
            spec.action(),
            isAdmin());
    return MessagingViews.at(RoutineGrantViews.createdResponse(created.value()), created.seq());
  }

  private ApiResponse deleteGrant(HttpExchange exchange, Map<String, String> params) {
    var deleted =
        grants.delete(
            MessagingEndpoints.personId(fdes), params.get("id"), params.get("grantId"), isAdmin());
    return MessagingViews.at(ApiResponse.noContent(), deleted.seq());
  }

  private ApiResponse deleteGrants(HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknown(query, GRANT_DELETE_QUERY);
    var deleted =
        grants.deleteMatching(
            MessagingEndpoints.personId(fdes),
            params.get("id"),
            query.get("channel_id"),
            isAdmin());
    return MessagingViews.at(ApiResponse.noContent(), deleted.seq());
  }

  private ApiResponse listTriggers(HttpExchange exchange, Map<String, String> params) {
    var list = triggers.listForRoutine(MessagingEndpoints.personId(fdes), params.get("id"));
    return MessagingViews.at(RoutineTriggerViews.listResponse(list.value()), list.seq());
  }

  private ApiResponse createTrigger(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var spec = RoutineTriggerViews.parseCreate(JsonBody.readMap(exchange));
    var created =
        triggers.create(MessagingEndpoints.personId(fdes), params.get("id"), spec, isAdmin());
    return MessagingViews.at(RoutineTriggerViews.createdResponse(created.value()), created.seq());
  }

  private ApiResponse updateTrigger(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var spec = RoutineTriggerViews.parseUpdate(JsonBody.readMap(exchange));
    var updated =
        triggers.update(
            MessagingEndpoints.personId(fdes),
            params.get("id"),
            params.get("triggerId"),
            spec,
            isAdmin());
    return MessagingViews.at(RoutineTriggerViews.triggerResponse(updated.value()), updated.seq());
  }

  private ApiResponse deleteTrigger(HttpExchange exchange, Map<String, String> params) {
    var seq =
        triggers.delete(
            MessagingEndpoints.personId(fdes),
            params.get("id"),
            params.get("triggerId"),
            isAdmin());
    return MessagingViews.at(ApiResponse.noContent(), seq);
  }

  private ApiResponse triggerWebhook(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    rateLimits.requireByAddress(exchange);
    var triggerId = params.get("triggerId");
    if (!triggers.hasWebhookTrigger(triggerId)) {
      throw invalidWebhookSecret();
    }
    if (!webhookLimiter.tryAcquire("trigger:" + triggerId)) {
      throw new ApiException(
          ErrorCode.RATE_LIMITED,
          "Too many webhook requests for this trigger.",
          "Retry after a short delay.");
    }
    var secret = exchange.getRequestHeaders().getFirst(WEBHOOK_SECRET_HEADER);
    if (!triggers.verifyWebhookSecret(triggerId, secret)) {
      throw invalidWebhookSecret();
    }
    var payload = readWebhookBody(exchange);
    var claimed =
        triggers
            .claimWebhookTrigger(triggerId, clock.instant())
            .orElseThrow(
                () -> new MessagingConflictException("Routine already has an active run."));
    var threadId = runner.executeTrigger(claimed, payload, null);
    var refreshed = routines.findRunById(claimed.run().id()).orElse(claimed.run());
    return RoutinesViews.runResponse(refreshed, threadId);
  }

  private static String readWebhookBody(HttpExchange exchange) throws IOException {
    var rawBytes = exchange.getRequestBody().readNBytes(MAX_WEBHOOK_BYTES + 1);
    if (rawBytes.length > MAX_WEBHOOK_BYTES) {
      throw new ApiException(
          ErrorCode.REQUEST_TOO_LARGE,
          "Webhook payload exceeds 64 KiB limit.",
          "Send a payload of at most 65536 bytes.");
    }
    return rawBytes.length == 0 ? null : new String(rawBytes, StandardCharsets.UTF_8);
  }

  private ApiResponse webhook(HttpExchange exchange, Map<String, String> params)
      throws IOException {
    rateLimits.requireByAddress(exchange);
    var routineId = params.get("id");
    if (!routines.hasWebhookRoutine(routineId)) {
      throw invalidWebhookSecret();
    }
    if (!webhookLimiter.tryAcquire(routineId)) {
      throw new ApiException(
          ErrorCode.RATE_LIMITED,
          "Too many webhook requests for this routine.",
          "Retry after a short delay.");
    }
    var secret = exchange.getRequestHeaders().getFirst(WEBHOOK_SECRET_HEADER);
    if (!routines.verifyWebhookSecret(routineId, secret)) {
      throw invalidWebhookSecret();
    }
    var payload = readWebhookBody(exchange);
    var claimed =
        routines
            .claimTriggered(routineId, "webhook", true, clock.instant())
            .orElseThrow(
                () -> new MessagingConflictException("Routine already has an active run."));
    var threadId = runner.execute(claimed, payload);
    var refreshed = routines.findRunById(claimed.run().id()).orElse(claimed.run());
    return RoutinesViews.runResponse(refreshed, threadId);
  }

  private static ApiException invalidWebhookSecret() {
    return new ApiException(
        ErrorCode.AUTHENTICATION_FAILED,
        "Invalid or missing routine webhook secret.",
        "Provide the routine's secret in the " + WEBHOOK_SECRET_HEADER + " header.");
  }
}
