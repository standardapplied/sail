/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.MessagingLimits;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.io.OutputStream;
import java.time.Duration;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Server-sent events handler for {@code GET /v1/stream?after=<cursor>} and owner of the stream's
 * periodic heartbeat and log-trim passes.
 */
public final class StreamHandler implements HttpHandler, RouteTable, AutoCloseable {

  static final Duration TRIM_INTERVAL = Duration.ofHours(1);

  private final MessagingRouter.Stores stores;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final PeriodicPass heartbeats;
  private final PeriodicPass trimmer;
  private final List<Route<StreamHandler>> routes =
      List.of(new Route<>("GET", "/v1/stream", Gate.MEMBERSHIP, this));

  public StreamHandler(MessagingRouter.Stores stores, ApiAuth auth, RateLimitGate rateLimits) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.heartbeats = new PeriodicPass("stream-heartbeat", stores.hub()::heartbeat);
    this.trimmer = new PeriodicPass("stream-trim", this::trim);
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  void start() {
    heartbeats.start(MessagingLimits.STREAM_HEARTBEAT);
    trimmer.start(TRIM_INTERVAL);
  }

  /**
   * Trims events older than {@link MessagingLimits#STREAM_WINDOW} from {@code stream_events} in
   * bounded batches until a batch comes back short.
   */
  int trim() {
    var cutoff = stores.clock().instant().minus(MessagingLimits.STREAM_WINDOW);
    var total = 0;
    int removed;
    do {
      removed = stores.streamLog().trim(cutoff);
      total += removed;
    } while (removed == MessagingLimits.STREAM_TRIM_BATCH);
    return total;
  }

  @Override
  public void close() {
    heartbeats.close();
    trimmer.close();
    stores.hub().close();
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    ApiExchange.handle(
        exchange,
        () -> {
          stream(exchange);
          return null;
        });
  }

  private void stream(HttpExchange exchange) {
    var personId = admit(exchange);
    var opened = stores.hub().open(stores.streamLog(), personId, askedCursor(exchange));
    try {
      sendHeaders(exchange);
      deliver(exchange, personId, opened);
    } catch (StreamRecheck.Ended | IOException ended) {
      return;
    } finally {
      stores.hub().unregister(opened.connection());
    }
  }

  private void deliver(HttpExchange exchange, String personId, StreamHub.Opened opened)
      throws IOException, StreamRecheck.Ended {
    var recheck = new StreamRecheck(() -> refusal(exchange, personId), stores.clock());
    try (var out = exchange.getResponseBody()) {
      try {
        writeOpening(out, opened);
        while (true) {
          var next = opened.connection().next();
          if (next.isEmpty()) {
            break;
          }
          recheck.recheck();
          var batch = next.get();
          if (!batch.isEmpty()) {
            writeBatch(out, batch);
          }
        }
      } catch (RuntimeException e) {
        ApiLog.unexpected(
            exchange.getRequestMethod() + " " + exchange.getRequestURI().getPath(), e);
      } finally {
        stores.hub().unregister(opened.connection());
      }
    }
  }

  private String admit(HttpExchange exchange) {
    auth.require(exchange);
    rateLimits.require(exchange);
    var path = ApiRouter.canonical(exchange.getRequestURI());
    return switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
      case RouteTable.Served.NotFound<StreamHandler> none -> throw ApiRouter.notFound();
      case RouteTable.Served.MethodNotAllowed<StreamHandler> wrong ->
          throw ApiRouter.methodNotAllowed();
      case RouteTable.Served.Match<StreamHandler>(var route, var params) ->
          personFor(exchange, route.gate());
    };
  }

  private String personFor(HttpExchange exchange, Gate gate) {
    var actor = ApiAuth.actorOf(exchange);
    return Actor.call(
        actor,
        () -> {
          gate.admit(actor);
          return MessagingEndpoints.personId(stores.fdes());
        });
  }

  private void sendHeaders(HttpExchange exchange) throws IOException {
    var headers = exchange.getResponseHeaders();
    headers.set("Content-Type", "text/event-stream; charset=utf-8");
    headers.set("Cache-Control", "no-cache");
    headers.set("Connection", "keep-alive");
    headers.set("X-Accel-Buffering", "no");
    exchange.sendResponseHeaders(200, 0);
  }

  private void writeOpening(OutputStream out, StreamHub.Opened opened) throws IOException {
    var hello = StreamConnection.Delivery.hello(stores.channels().serverId(), opened.cursor());
    if (opened.reset()) {
      writeBatch(out, List.of(hello, StreamConnection.Delivery.reset(opened.position())));
    } else {
      writeBatch(out, List.of(hello));
    }
  }

  private static void writeBatch(OutputStream out, List<StreamConnection.Delivery> batch)
      throws IOException {
    if (batch.size() == 1) {
      out.write(batch.getFirst().frame());
      out.flush();
      return;
    }
    var length = 0;
    for (var delivery : batch) {
      length += delivery.frame().length;
    }
    var joined = new byte[length];
    var offset = 0;
    for (var delivery : batch) {
      var frame = delivery.frame();
      System.arraycopy(frame, 0, joined, offset, frame.length);
      offset += frame.length;
    }
    out.write(joined);
    out.flush();
  }

  private Optional<ApiError> refusal(HttpExchange exchange, String personId) {
    try {
      auth.require(exchange);
      var current = personFor(exchange, routes.getFirst().gate());
      if (!personId.equals(current)) {
        throw new ApiException(
            ErrorCode.FORBIDDEN, "This credential no longer acts for the stream's person.");
      }
      return Optional.empty();
    } catch (ApiException e) {
      return Optional.of(e.error());
    }
  }

  private static Optional<String> askedCursor(HttpExchange exchange) {
    var headers = exchange.getRequestHeaders();
    if (headers.containsKey("Last-Event-ID")) {
      return Optional.of(Objects.toString(headers.getFirst("Last-Event-ID"), ""));
    }
    var query = ApiExchange.query(exchange.getRequestURI());
    return query.containsKey("after") ? Optional.of(query.get("after")) : Optional.empty();
  }
}
