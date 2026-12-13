/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Rebinding;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.store.SpecStore;
import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.channels.ServerSocketChannel;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.UnaryOperator;

public final class SailApiServer implements AutoCloseable {

  /**
   * How clients on the box's private network reach it beside loopback: {@code api}, one more
   * address the same routes, gates and credentials answer at, and {@code terminal}, the ticket door
   * of the terminal host's TCP listener. {@link #NONE} binds nothing more and offers no ticket.
   */
  public record PrivateNetwork(
      Optional<InetSocketAddress> api, Optional<TerminalTickets> terminal) {
    public static final PrivateNetwork NONE =
        new PrivateNetwork(Optional.empty(), Optional.empty());
  }

  /** Messaging stores and agent-turn coordinator mounted beside the API router when present. */
  public record Messaging(
      MessagingRouter.Stores stores, MessagingRouter.Turns turns, Environments environments) {

    public Messaging {
      Objects.requireNonNull(stores, "stores");
      Objects.requireNonNull(turns, "turns");
      Objects.requireNonNull(environments, "environments");
    }

    public static Messaging of(MessagingRouter.Stores stores) {
      return new Messaging(
          stores,
          MessagingRouter.Turns.none(stores),
          Environments.withoutEngine(stores.environments()));
    }

    public static Messaging of(
        MessagingRouter.Stores stores, MessagingRouter.Turns turns, Environments environments) {
      return new Messaging(stores, turns, environments);
    }
  }

  private final HttpServer server;
  private final Optional<Rebinding> privateListener;
  private final Optional<PeriodicPass> rebinding;
  private final List<Mount> mounts = new ArrayList<>();
  private volatile HttpServer privateServer;
  private final Optional<Path> listening;
  private final ExecutorService executor;
  private final EventBus eventBus;
  private final EventBus.Subscription persisterSubscription;
  private final EventBus.Subscription webhookSubscription;
  private final EventBus.Subscription specLifecycleSubscription;
  private final EventBus.Subscription reviewSubscription;
  private final SseHandler sseHandler;
  private final StreamHandler streamHandler;
  private final LocalApiSocket socketListener;
  private final List<RouteTable> tables = new ArrayList<>();

  /** A context every listener serves: its path, and its handler. */
  private record Mount(String path, HttpHandler handler) {}

  /**
   * Construct with {@code auth}. When {@code eventBus} is non-null, the persister is registered as
   * a subscriber, the SSE handler is mounted, and a Unix-socket events listener is started at
   * {@code socketPath} (none when null) so project containers can publish events without going over
   * TCP.
   */
  SailApiServer(
      String host,
      int port,
      Operations operations,
      ApiAuth auth,
      EventBus eventBus,
      EventSubscriber auditSubscriber,
      Path socketPath)
      throws IOException {
    this(host, port, operations, auth, eventBus, auditSubscriber, socketPath, null);
  }

  /**
   * Full control-plane constructor with a caller-supplied {@link ApiAuth} (e.g. {@link
   * SessionAwareAuth}, which accepts both login sessions and API tokens), the UDS path, and the
   * passkey endpoints mounted at {@code /v1/auth} when {@code passkeyHandler} is non-null.
   */
  public SailApiServer(
      String host,
      int port,
      Operations operations,
      ApiAuth auth,
      EventBus eventBus,
      EventSubscriber auditSubscriber,
      Path socketPath,
      WebauthnAuthHandler passkeyHandler)
      throws IOException {
    this(
        host,
        port,
        operations,
        auth,
        eventBus,
        auditSubscriber,
        socketPath,
        passkeyHandler,
        null,
        null);
  }

  /**
   * The constructor tests build, which sends no webhooks: as the full one with no notifications
   * resolver. {@code specStore} wires the spec-lifecycle reactor and {@code reviewController} wires
   * the review pipeline. When the review controller is present it owns the {@code in_progress ->
   * review} transition (and the review that follows), so the lifecycle reactor — which only
   * performs that transition — is not also subscribed; exactly one handler advances a stopped
   * agent's spec.
   */
  public SailApiServer(
      String host,
      int port,
      Operations operations,
      ApiAuth auth,
      EventBus eventBus,
      EventSubscriber auditSubscriber,
      Path socketPath,
      WebauthnAuthHandler passkeyHandler,
      SpecStore specStore,
      ReviewPipelineController reviewController)
      throws IOException {
    this(
        host,
        port,
        operations,
        auth,
        eventBus,
        auditSubscriber,
        socketPath,
        passkeyHandler,
        specStore,
        reviewController,
        new RateLimitGate(),
        project -> null,
        SseHandler.RoomTurns.NONE,
        PrivateNetwork.NONE,
        Optional.empty());
  }

  /**
   * The constructor the server runs: {@code rateLimits} gates every context served over TCP (a test
   * pins a tiny budget), {@code notifications} says what each project wants sent by webhook, {@code
   * turns} is what a room's stream is first told, {@code network} where else the API listens and
   * how a terminal ticket is issued, and {@code messaging} the stores for channels, threads and
   * messages, mounted when there are any. Every context is served on loopback and, when {@code
   * network} names one, on the private address, which is bound once it can be ({@link #tick}):
   * loopback and the socket never wait on it.
   */
  public SailApiServer(
      String host,
      int port,
      Operations operations,
      ApiAuth auth,
      EventBus eventBus,
      EventSubscriber auditSubscriber,
      Path socketPath,
      WebauthnAuthHandler passkeyHandler,
      SpecStore specStore,
      ReviewPipelineController reviewController,
      RateLimitGate rateLimits,
      ProjectNotificationsResolver notifications,
      SseHandler.RoomTurns turns,
      PrivateNetwork network,
      Optional<Messaging> messaging)
      throws IOException {
    this.eventBus = eventBus;
    this.persisterSubscription =
        eventBus != null && auditSubscriber != null ? eventBus.subscribe(auditSubscriber) : null;
    this.webhookSubscription =
        eventBus != null ? eventBus.subscribe(WebhookReactor.sending(notifications)) : null;
    this.reviewSubscription =
        eventBus != null && reviewController != null ? eventBus.subscribe(reviewController) : null;
    this.specLifecycleSubscription =
        eventBus != null && specStore != null && reviewController == null
            ? eventBus.subscribe(new SpecLifecycleReactor(specStore))
            : null;
    server = HttpServer.create(new InetSocketAddress(host, port), 32);
    listening = Optional.ofNullable(socketPath).map(SailApiServer::listeningOf);
    privateListener =
        network
            .api()
            .map(
                address ->
                    new Rebinding(
                        "The API's private address "
                            + ListenConfig.hostPort(address)
                            + " ('"
                            + ListenConfig.API
                            + "')",
                        () -> listenPrivately(address),
                        said -> System.err.println("  [api-listen] " + said)));
    rebinding = privateListener.map(listener -> new PeriodicPass("api-listen", this::rebind));
    executor = Executors.newVirtualThreadPerTaskExecutor();
    var apiRouter =
        new ApiRouter(operations, auth, rateLimits, new AgentLogStreamer(auth), network.terminal());
    serve("/", apiRouter, UnaryOperator.identity());
    if (messaging.isPresent()) {
      var mounted = messaging.get();
      streamHandler = new StreamHandler(mounted.stores(), auth, rateLimits);
      serveMessaging(
          new MessagingRouter(
              mounted.stores(),
              mounted.turns(),
              mounted.environments(),
              network.terminal(),
              auth,
              rateLimits),
          streamHandler,
          apiRouter);
    } else {
      streamHandler = null;
    }
    if (passkeyHandler != null) {
      serve("/v1/auth", passkeyHandler, rateLimits::wrap);
      var pages = new WebauthnPageHandler();
      serve("/login", pages, rateLimits::wrap);
      serve("/enroll", pages, rateLimits::wrap);
    }
    if (eventBus != null) {
      sseHandler = new SseHandler(eventBus, auth, turns, operations.changes());
      serve("/v1/events/stream", sseHandler, rateLimits::wrap);
      socketListener = socketPath == null ? null : new LocalApiSocket(operations, socketPath);
    } else {
      sseHandler = null;
      socketListener = null;
    }
    server.setExecutor(executor);
  }

  /**
   * Serves the messaging routes beside the API's. The JDK's server picks the context with the
   * longest matching prefix, so {@code /v1/me} alone would take {@code /v1/me/preferences} from the
   * API router: it keeps everything under {@code /v1/me/}.
   */
  private void serveMessaging(MessagingRouter messaging, StreamHandler stream, ApiRouter api) {
    serve("/v1/me/", api, UnaryOperator.identity());
    serve("/v1/me", messaging, UnaryOperator.identity());
    serve("/v1/channels", messaging, UnaryOperator.identity());
    serve("/v1/threads", messaging, UnaryOperator.identity());
    serve("/v1/inbox", messaging, UnaryOperator.identity());
    serve("/v1/stream", stream, UnaryOperator.identity());
  }

  /**
   * Binds the private address and serves there every context loopback serves. The JDK's server
   * keeps the socket it could not bind open for good, so the address is first tried with a channel
   * this closes either way: a try while another holds the address leaves nothing open.
   */
  private void listenPrivately(InetSocketAddress address) throws IOException {
    try (var trial = ServerSocketChannel.open()) {
      trial.bind(address);
    }
    var listener = HttpServer.create(address, 32);
    for (var each : mounts) {
      mount(listener, each.path(), each.handler());
    }
    listener.setExecutor(executor);
    listener.start();
    privateServer = listener;
    if (listening.isPresent()) {
      ListenConfig.say(listening.get(), listener.getAddress());
    }
  }

  /**
   * Where the server whose socket is {@code socket} says what its private address is bound to,
   * while it is: the one account of what the running API listens on, which {@code sail host status}
   * reads.
   */
  public static Path listeningOf(Path socket) {
    return socket.resolveSibling("api.listening");
  }

  /**
   * One pass at {@code nowNanos}: binds the private address when it is not yet bound and its
   * backoff has passed. A timer drives it each second; tests drive it with synthetic time.
   */
  public void tick(long nowNanos) {
    privateListener.ifPresent(listener -> listener.tick(nowNanos));
  }

  private void rebind() {
    tick(System.nanoTime());
  }

  /**
   * Serves {@code table} at {@code path}, through {@code limit}: every context this server serves
   * is a route table, so every path it answers declares its gates.
   */
  private <T extends HttpHandler & RouteTable> void serve(
      String path, T table, UnaryOperator<HttpHandler> limit) {
    var handler = limit.apply(table);
    mount(server, path, handler);
    mounts.add(new Mount(path, handler));
    if (!tables.contains(table)) {
      tables.add(table);
    }
  }

  /** Creates {@code path} on {@code listener}: the one place a context of this server is made. */
  private static void mount(HttpServer listener, String path, HttpHandler handler) {
    PrivateAttributes.context(listener, path, handler);
  }

  /**
   * The route table of every context this server serves, in the order it mounted them: the hook
   * {@code RouteGateSweepTest} pins the tables through, read by nothing else.
   */
  List<RouteTable> tables() {
    return List.copyOf(tables);
  }

  public void start() throws IOException {
    server.start();
    rebind();
    rebinding.ifPresent(pass -> pass.start(Duration.ofSeconds(1)));
    if (streamHandler != null) {
      streamHandler.start();
    }
    if (socketListener != null) {
      socketListener.start();
    }
  }

  public int port() {
    return server.getAddress().getPort();
  }

  /** The private address the API listens on beside loopback, when it does. */
  public Optional<InetSocketAddress> privateAddress() {
    return Optional.ofNullable(privateServer).map(HttpServer::getAddress);
  }

  /** Returns the event bus, or {@code null} when the server was constructed without one. */
  public EventBus eventBus() {
    return eventBus;
  }

  /** Returns the SSE handler, or {@code null} when no bus was configured. */
  public SseHandler sseHandler() {
    return sseHandler;
  }

  /** Returns the local Unix-socket API, or {@code null} when no bus was configured. */
  public LocalApiSocket socketListener() {
    return socketListener;
  }

  @Override
  public void close() {
    if (socketListener != null) {
      socketListener.close();
    }
    if (reviewSubscription != null) {
      reviewSubscription.close();
    }
    if (specLifecycleSubscription != null) {
      specLifecycleSubscription.close();
    }
    if (webhookSubscription != null) {
      webhookSubscription.close();
    }
    if (persisterSubscription != null) {
      persisterSubscription.close();
    }
    if (eventBus != null) {
      eventBus.close();
    }
    if (streamHandler != null) {
      streamHandler.close();
    }
    rebinding.ifPresent(PeriodicPass::close);
    server.stop(0);
    if (privateServer != null) {
      privateServer.stop(0);
    }
    listening.ifPresent(ListenConfig::unsay);
    executor.close();
  }
}
