/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Rebinding;
import ai.singlr.sail.config.ListenConfig;
import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.channels.ServerSocketChannel;
import java.nio.file.Files;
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
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      Environments environments,
      RunnerRouter.Tunnel tunnel) {

    public Messaging {
      Objects.requireNonNull(stores, "stores");
      Objects.requireNonNull(turns, "turns");
      Objects.requireNonNull(environments, "environments");
      Objects.requireNonNull(tunnel, "tunnel");
    }

    public static Messaging of(MessagingRouter.Stores stores) {
      return new Messaging(
          stores,
          MessagingRouter.Turns.none(stores),
          Environments.withoutEngine(stores),
          RunnerRouter.Tunnel.none());
    }

    public static Messaging of(
        MessagingRouter.Stores stores, MessagingRouter.Turns turns, Environments environments) {
      return new Messaging(stores, turns, environments, RunnerRouter.Tunnel.none());
    }

    public static Messaging of(
        MessagingRouter.Stores stores,
        MessagingRouter.Turns turns,
        Environments environments,
        RunnerRouter.Tunnel tunnel) {
      return new Messaging(stores, turns, environments, tunnel);
    }
  }

  private final HttpServer server;
  private final Optional<Rebinding> privateListener;
  private final Optional<PeriodicPass> rebinding;
  private final List<Mount> mounts = new ArrayList<>();
  private volatile HttpServer privateServer;
  private final Optional<Path> listening;
  private final ExecutorService executor;
  private final StreamHandler streamHandler;
  private final List<RouteTable> tables = new ArrayList<>();

  /** A context every listener serves: its path, and its handler. */
  private record Mount(String path, HttpHandler handler) {}

  public SailApiServer(
      String host,
      int port,
      Operations operations,
      ApiAuth auth,
      Path listeningDir,
      WebauthnAuthHandler passkeyHandler)
      throws IOException {
    this(
        host,
        port,
        operations,
        auth,
        listeningDir,
        passkeyHandler,
        new RateLimitGate(),
        PrivateNetwork.NONE,
        Optional.empty());
  }

  public SailApiServer(
      String host,
      int port,
      Operations operations,
      ApiAuth auth,
      Path listeningDir,
      WebauthnAuthHandler passkeyHandler,
      RateLimitGate rateLimits,
      PrivateNetwork network,
      Optional<Messaging> messaging)
      throws IOException {
    server = HttpServer.create(new InetSocketAddress(host, port), 32);
    listening = Optional.ofNullable(listeningDir).map(SailApiServer::listeningOf);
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
    var apiRouter = new ApiRouter(operations, auth, rateLimits, network.terminal());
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
          new RunnerRouter(
              mounted.stores().runners(),
              mounted.stores().fdes(),
              mounted.tunnel(),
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
    server.setExecutor(executor);
  }

  private void serveMessaging(
      MessagingRouter messaging, RunnerRouter runners, StreamHandler stream, ApiRouter api) {
    serve("/v1/me/", api, UnaryOperator.identity());
    serve("/v1/me", messaging, UnaryOperator.identity());
    serve("/v1/server", messaging, UnaryOperator.identity());
    serve("/v1/tasks", messaging, UnaryOperator.identity());
    serve("/v1/running", messaging, UnaryOperator.identity());
    serve("/v1/terminals", messaging, UnaryOperator.identity());
    serve("/v1/channels", messaging, UnaryOperator.identity());
    serve("/v1/threads", messaging, UnaryOperator.identity());
    serve("/v1/inbox", messaging, UnaryOperator.identity());
    serve("/v1/runners", runners, UnaryOperator.identity());
    serve("/v1/stream", stream, UnaryOperator.identity());
  }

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
   * Where the server whose run directory is {@code runDir} (or a sibling file path inside it) says
   * what its private address is bound to, while it is.
   */
  public static Path listeningOf(Path socketOrDir) {
    return socketOrDir.resolveSibling("api.listening");
  }

  public void tick(long nowNanos) {
    privateListener.ifPresent(listener -> listener.tick(nowNanos));
  }

  private void rebind() {
    tick(System.nanoTime());
  }

  private <T extends HttpHandler & RouteTable> void serve(
      String path, T table, UnaryOperator<HttpHandler> limit) {
    var handler = limit.apply(table);
    mount(server, path, handler);
    mounts.add(new Mount(path, handler));
    if (!tables.contains(table)) {
      tables.add(table);
    }
  }

  private static void mount(HttpServer listener, String path, HttpHandler handler) {
    PrivateAttributes.context(listener, path, handler);
  }

  List<RouteTable> tables() {
    return List.copyOf(tables);
  }

  public void start() throws IOException {
    if (listening.isPresent()) {
      var dir = listening.get().getParent();
      if (dir != null) {
        Files.createDirectories(dir);
      }
    }
    server.start();
    rebind();
    rebinding.ifPresent(pass -> pass.start(Duration.ofSeconds(1)));
    if (streamHandler != null) {
      streamHandler.start();
    }
  }

  public int port() {
    return server.getAddress().getPort();
  }

  public Optional<InetSocketAddress> privateAddress() {
    return Optional.ofNullable(privateServer).map(HttpServer::getAddress);
  }

  @Override
  public void close() {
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
