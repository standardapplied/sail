/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.ThreadVisibility;
import ai.singlr.sail.traces.ColdTraceStore;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * Read-only HTTP router for cold trace metadata inspection ({@code GET /v1/traces} and {@code GET
 * /v1/traces/{id}}), strictly filtering every trace by the caller's thread visibility.
 */
public final class TracesRouter implements HttpHandler, RouteTable {

  private static final int DEFAULT_LIMIT = 50;
  private static final int MAX_SCAN = 200;
  private static final Set<String> LIST_QUERY = Set.of("thread_id", "limit");

  @FunctionalInterface
  private interface Endpoint {
    ApiResponse run(HttpExchange exchange, Map<String, String> params);
  }

  private final Sqlite db;
  private final FdeStore fdes;
  private final ThreadStore threads;
  private final ColdTraceStore traces;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<Endpoint>> routes;

  public TracesRouter(
      Sqlite db,
      FdeStore fdes,
      ThreadStore threads,
      ColdTraceStore traces,
      ApiAuth auth,
      RateLimitGate rateLimits) {
    this.db = Objects.requireNonNull(db, "db");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.threads = Objects.requireNonNull(threads, "threads");
    this.traces = traces;
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.routes =
        List.of(
            new Route<>("GET", "/v1/traces", Gate.MEMBERSHIP, this::list),
            new Route<>("GET", "/v1/traces/{id}", Gate.MEMBERSHIP, this::detail));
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
      case Served.NotFound<Endpoint> none -> throw ApiRouter.notFound();
      case Served.MethodNotAllowed<Endpoint> wrong -> throw ApiRouter.methodNotAllowed();
      case Served.Match<Endpoint>(var matched, var params) -> {
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              matched.gate().admit(actor);
              try {
                return matched.handler().run(exchange, params);
              } catch (MessagingNotFoundException e) {
                throw new ApiException(ErrorCode.NOT_FOUND, e.getMessage());
              }
            });
      }
    };
  }

  private ApiResponse list(HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, LIST_QUERY);
    var personId = MessagingEndpoints.personId(fdes);
    var threadFilter = query.get("thread_id");
    var limitArg = MessagingRequest.limit(query);
    var limit = limitArg == null ? DEFAULT_LIMIT : Math.min(limitArg, MAX_SCAN);
    if (traces == null) {
      return listResponse(List.of());
    }
    if (threadFilter != null && !canSeeThread(personId, threadFilter)) {
      throw MessagingNotFoundException.thread();
    }
    var candidates = traces.listRecent(threadFilter, threadFilter == null ? MAX_SCAN : limit);
    var visibleIds =
        threadFilter != null
            ? Set.<String>of()
            : ThreadVisibility.visibleThreadIds(
                db,
                personId,
                candidates.stream().map(ColdTraceStore.TraceRecord::threadId).toList());
    var visible = new ArrayList<Map<String, Object>>(Math.min(candidates.size(), limit));
    for (var record : candidates) {
      if (threadFilter != null || visibleIds.contains(record.threadId())) {
        visible.add(traceMap(record));
        if (visible.size() >= limit) {
          break;
        }
      }
    }
    return listResponse(visible);
  }

  private ApiResponse detail(HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var personId = MessagingEndpoints.personId(fdes);
    if (traces == null) {
      throw MessagingNotFoundException.trace();
    }
    var record = traces.find(params.get("id")).orElseThrow(MessagingNotFoundException::trace);
    if (!canSeeThread(personId, record.threadId())) {
      throw MessagingNotFoundException.trace();
    }
    var body = traceMap(record);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return ApiResponse.ok(body);
  }

  private boolean canSeeThread(String personId, String threadId) {
    try {
      threads.thread(personId, threadId);
      return true;
    } catch (MessagingNotFoundException
        | MessagingRefusedException
        | IllegalArgumentException hidden) {
      return false;
    }
  }

  private static ApiResponse listResponse(List<Map<String, Object>> items) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("traces", items);
    return ApiResponse.ok(body);
  }

  static Map<String, Object> traceMap(ColdTraceStore.TraceRecord r) {
    var map = new LinkedHashMap<String, Object>();
    map.put("trace_id", r.traceId());
    map.put("run_id", r.runId());
    map.put("thread_id", r.threadId());
    map.put("agent_id", r.agentId());
    map.put("runtime_kind", r.runtimeKind());
    map.put("model", r.model());
    map.put("status", r.status());
    map.put("tokens_in", r.tokensIn());
    map.put("tokens_out", r.tokensOut());
    map.put("cost_micro_usd", r.costMicroUsd());
    if (r.billingSource() != null) {
      map.put("billing_source", r.billingSource());
      if ("api_key".equals(r.billingSource())) {
        map.put("cost_cents", Math.round(r.costMicroUsd() / 10_000.0));
      }
    }
    if (r.humanApproved() != null) {
      map.put("human_approved", r.humanApproved());
    }
    if (r.humanSteered()) {
      map.put("human_steered", true);
    }
    if (r.zfsReverted()) {
      map.put("zfs_reverted", true);
    }
    if (r.taskOutcome() != null) {
      map.put("task_outcome", r.taskOutcome());
    }
    map.put("cloaked", r.cloaked());
    map.put("rl_eligible", r.rlEligible());
    map.put("created_at", DateTimeUtils.format(r.createdAt()));
    return map;
  }
}
