/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.MessagingLimits;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.io.OutputStream;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * Server-sent events handler for {@code GET /v1/stream?after=<cursor>&words=all|focused} and focus
 * updates ({@code PUT /v1/stream/{stream_id}/focus}), plus owner of the stream's periodic passes:
 * the heartbeat, the log's trim, task claims' lapse and inbox snoozes' end.
 */
public final class StreamHandler implements HttpHandler, RouteTable, AutoCloseable {

  @FunctionalInterface
  private interface Endpoint {
    ApiResponse run(String personId, HttpExchange exchange, Map<String, String> params)
        throws IOException;
  }

  static final Duration TRIM_INTERVAL = Duration.ofHours(1);
  static final Duration EXTERNAL_TERMINAL_POLL = Duration.ofMillis(500);

  private final MessagingRouter.Stores stores;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final PeriodicPass heartbeats;
  private final PeriodicPass trimmer;
  private final PeriodicPass taskClaims;
  private final PeriodicPass inboxSnoozes;
  private final PeriodicPass terminalSessions;
  private final List<Route<Endpoint>> routes =
      List.of(
          new Route<>("GET", "/v1/stream", Gate.MEMBERSHIP, this::stream),
          new Route<>("PUT", "/v1/stream/{stream_id}/focus", Gate.MEMBERSHIP, this::putFocus));

  public StreamHandler(MessagingRouter.Stores stores, ApiAuth auth, RateLimitGate rateLimits) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.heartbeats = new PeriodicPass("stream-heartbeat", stores.hub()::heartbeat);
    this.trimmer = new PeriodicPass("stream-trim", this::trim);
    this.taskClaims = new PeriodicPass("task-claims", this::lapseTaskClaims);
    this.inboxSnoozes = new PeriodicPass("inbox-snoozes", this::wakeInboxSnoozes);
    this.terminalSessions =
        new PeriodicPass("stream-terminal-sessions", this::forwardExternalTerminalSessions);
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  void start() {
    stores.hub().externalRelay.resetTo(stores.streamLog().position());
    heartbeats.start(MessagingLimits.STREAM_HEARTBEAT);
    trimmer.start(TRIM_INTERVAL);
    taskClaims.start(MessagingLimits.TASK_LAPSE_PASS);
    inboxSnoozes.start(MessagingLimits.INBOX_WAKE_PASS);
    terminalSessions.start(EXTERNAL_TERMINAL_POLL);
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

  /** Lapses due task claims in bounded batches until a batch comes back short. */
  int lapseTaskClaims() {
    var total = 0;
    int lapsed;
    do {
      lapsed = stores.tasks().lapse();
      total += lapsed;
    } while (lapsed == MessagingLimits.TASK_LAPSE_BATCH);
    return total;
  }

  /** Opens inbox items whose snooze has ended in bounded batches until a batch comes back short. */
  int wakeInboxSnoozes() {
    var total = 0;
    int woken;
    do {
      woken = stores.inbox().wake();
      total += woken;
    } while (woken == MessagingLimits.INBOX_WAKE_BATCH);
    return total;
  }

  /**
   * Relays {@code terminal.sessions.changed} events appended to {@code stream_events} by another
   * process (such as {@code sail-pty-host}) to live connections in this server's {@link StreamHub}.
   * Skips the database entirely when no stream connection is open.
   */
  int forwardExternalTerminalSessions() {
    return stores
        .hub()
        .relayExternalTerminalSessions(stores.streamLog(), MessagingLimits.STREAM_PAGE);
  }

  @Override
  public void close() {
    heartbeats.close();
    trimmer.close();
    taskClaims.close();
    inboxSnoozes.close();
    terminalSessions.close();
    stores.hub().close();
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    ApiExchange.handle(exchange, () -> dispatch(exchange));
  }

  private ApiResponse dispatch(HttpExchange exchange) throws IOException {
    auth.require(exchange);
    rateLimits.require(exchange);
    var path = ApiRouter.canonical(exchange.getRequestURI());
    return switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
      case RouteTable.Served.NotFound<Endpoint> none -> throw ApiRouter.notFound();
      case RouteTable.Served.MethodNotAllowed<Endpoint> wrong -> throw ApiRouter.methodNotAllowed();
      case RouteTable.Served.Match<Endpoint>(var route, var params) -> {
        var personId = personFor(exchange, route.gate());
        yield route.handler().run(personId, exchange, params);
      }
    };
  }

  private ApiResponse stream(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    var focusedWords = StreamFocus.parseFocusedWords(query);
    var credential = Secrets.hash(ApiAuth.credentialOf(exchange));
    var opened =
        stores
            .hub()
            .open(
                stores.streamLog(),
                personId,
                credential,
                askedCursor(exchange, query),
                focusedWords);
    try {
      requireStill(exchange, personId);
      sendHeaders(exchange);
      deliver(exchange, personId, opened);
    } catch (StreamRecheck.Ended | IOException ended) {
      return null;
    } finally {
      stores.hub().unregister(opened.connection());
    }
    return null;
  }

  private ApiResponse putFocus(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var threadIds = StreamFocus.parseFocusBody(JsonBody.readMap(exchange));
    if (!stores.hub().setFocus(params.get("stream_id"), personId, threadIds)) {
      throw new ApiException(ErrorCode.NOT_FOUND, "Stream not found.");
    }
    return ApiResponse.noContent();
  }

  private void deliver(HttpExchange exchange, String personId, StreamHub.Opened opened)
      throws IOException, StreamRecheck.Ended {
    var recheck = new StreamRecheck(() -> refusal(exchange, personId), stores.clock());
    try (var out = exchange.getResponseBody()) {
      try {
        writeBatch(
            out,
            List.of(
                StreamConnection.Delivery.hello(
                    stores.channels().serverId(),
                    stores.channels().serverName(),
                    opened.connection().streamId(),
                    opened.cursor())));
        while (true) {
          var next = opened.connection().next();
          if (next.isEmpty()) {
            break;
          }
          recheck.recheck();
          writeBatch(out, next.get());
        }
      } catch (RuntimeException e) {
        ApiLog.unexpected(
            exchange.getRequestMethod() + " " + exchange.getRequestURI().getPath(), e);
      } finally {
        stores.hub().unregister(opened.connection());
      }
    }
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

  /**
   * Writes {@code batch} as one write and one flush. An empty batch (a replay page that held
   * nothing for this reader) writes no bytes: the JDK's chunked response stream sends no chunk for
   * a zero-length write, which a test holds it to.
   */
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
      requireStill(exchange, personId);
      return Optional.empty();
    } catch (ApiException e) {
      return Optional.of(e.error());
    }
  }

  /**
   * Authenticates {@code exchange} again and refuses unless its credential still acts for {@code
   * personId}. The hub ends a stream the moment its person or credential goes, but only one it
   * already holds: this is asked once more after the stream is registered and before its first
   * byte, so a removal that committed between the request's authentication and the registration is
   * answered as the request it refused, never served until the next recheck.
   */
  private void requireStill(HttpExchange exchange, String personId) {
    auth.require(exchange);
    var current = personFor(exchange, routes.getFirst().gate());
    if (!personId.equals(current)) {
      throw new ApiException(
          ErrorCode.FORBIDDEN, "This credential no longer acts for the stream's person.");
    }
  }

  private static Optional<String> askedCursor(HttpExchange exchange, Map<String, String> query) {
    var headers = exchange.getRequestHeaders();
    if (headers.containsKey("Last-Event-ID")) {
      return Optional.of(Objects.toString(headers.getFirst("Last-Event-ID"), ""));
    }
    return query.containsKey("after") ? Optional.of(query.get("after")) : Optional.empty();
  }
}
