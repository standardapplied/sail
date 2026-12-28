/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.common.Rebinding;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.connector.ConnectorHealthChecker;
import ai.singlr.sail.connector.ConnectorRouter;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.CustomMcpConnectorProvider;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.traces.ColdTraceStore;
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
import java.util.function.ToLongFunction;
import java.util.function.UnaryOperator;

public final class SailApiServer implements AutoCloseable {

  /**
   * How clients on the box's private network reach it beside loopback: {@code api}, one more
   * address the same routes, gates and credentials answer at, and {@code terminal}, the ticket door
   * of the terminal host's TCP listener. {@link #NONE} binds nothing more and offers no ticket.
   */
  public record PrivateNetwork(
      Optional<InetSocketAddress> api,
      Optional<TerminalTickets> terminal,
      Optional<ai.singlr.sail.runner.RemoteTerminalRelay> remoteTerminal,
      ToLongFunction<String> terminalAttentionCount) {
    public static final ToLongFunction<String> NO_TERMINAL_ATTENTION =
        PrivateNetwork::noTerminalAttention;
    public static final PrivateNetwork NONE =
        new PrivateNetwork(
            Optional.empty(), Optional.empty(), Optional.empty(), NO_TERMINAL_ATTENTION);

    public PrivateNetwork {
      Objects.requireNonNull(terminalAttentionCount, "terminalAttentionCount");
    }

    public PrivateNetwork(Optional<InetSocketAddress> api, Optional<TerminalTickets> terminal) {
      this(api, terminal, Optional.empty(), NO_TERMINAL_ATTENTION);
    }

    public PrivateNetwork(
        Optional<InetSocketAddress> api,
        Optional<TerminalTickets> terminal,
        Optional<ai.singlr.sail.runner.RemoteTerminalRelay> remoteTerminal) {
      this(api, terminal, remoteTerminal, NO_TERMINAL_ATTENTION);
    }

    private static long noTerminalAttention(String ignored) {
      return 0L;
    }
  }

  /** Connector registry, box OAuth app store, OAuth token client, and pending PKCE flow store. */
  public record Connectors(
      OAuthAppStore oauthApps,
      ConnectorStore store,
      OAuthTokenClient oauthClient,
      PendingOAuthStore pendingOAuth,
      String defaultOrigin,
      ConnectorHealthChecker healthChecker) {

    public Connectors(
        OAuthAppStore oauthApps,
        ConnectorStore store,
        OAuthTokenClient oauthClient,
        PendingOAuthStore pendingOAuth,
        String defaultOrigin) {
      this(oauthApps, store, oauthClient, pendingOAuth, defaultOrigin, null);
    }

    public Connectors {
      Objects.requireNonNull(oauthApps, "oauthApps");
      Objects.requireNonNull(store, "store");
      Objects.requireNonNull(oauthClient, "oauthClient");
      Objects.requireNonNull(pendingOAuth, "pendingOAuth");
    }

    public Connectors withDefaultOrigin(String origin) {
      return new Connectors(oauthApps, store, oauthClient, pendingOAuth, origin, healthChecker);
    }

    public Connectors withHealthChecker(ConnectorHealthChecker customHealthChecker) {
      return new Connectors(
          oauthApps, store, oauthClient, pendingOAuth, defaultOrigin, customHealthChecker);
    }

    public static Connectors open(MessagingRouter.Stores stores) {
      var secrets = IntegrationSecrets.defaultKey();
      return new Connectors(
          new OAuthAppStore(stores.db(), secrets, stores.clock()),
          new ConnectorStore(stores.db(), secrets, stores.clock()),
          new OAuthTokenClient(stores.clock()),
          new PendingOAuthStore(stores.clock()),
          null,
          null);
    }
  }

  /** Routines, triggers, skills, connectors, wakes, and cold traces on API. */
  public record Automation(
      RoutineStore routines,
      RoutineTriggerStore triggers,
      SkillRegistryStore skills,
      RateLimiter webhookLimiter,
      WakeStore wakes,
      ColdTraceStore traces,
      Connectors connectors) {

    private static final int WEBHOOK_RPM = 30;
    private static final int WEBHOOK_BURST = 10;

    public Automation(
        RoutineStore routines,
        RoutineTriggerStore triggers,
        SkillRegistryStore skills,
        RateLimiter webhookLimiter,
        WakeStore wakes,
        ColdTraceStore traces) {
      this(routines, triggers, skills, webhookLimiter, wakes, traces, null);
    }

    public Automation {
      Objects.requireNonNull(routines, "routines");
      Objects.requireNonNull(triggers, "triggers");
      Objects.requireNonNull(skills, "skills");
      Objects.requireNonNull(webhookLimiter, "webhookLimiter");
    }

    public Automation withTraces(ColdTraceStore coldTraces) {
      return new Automation(
          routines, triggers, skills, webhookLimiter, wakes, coldTraces, connectors);
    }

    public Automation withConnectors(Connectors nextConnectors) {
      return new Automation(
          routines,
          triggers,
          skills,
          webhookLimiter,
          wakes,
          traces,
          Objects.requireNonNull(nextConnectors, "connectors"));
    }

    public static Automation open(MessagingRouter.Stores stores) {
      return new Automation(
          new RoutineStore(stores.db(), stores.clock()),
          new RoutineTriggerStore(stores.db(), stores.clock()),
          new SkillRegistryStore(stores.db(), stores.clock()),
          RateLimiter.perMinute(WEBHOOK_RPM, WEBHOOK_BURST),
          new WakeStore(stores.db(), stores.clock()),
          null,
          Connectors.open(stores));
    }
  }

  /** Messaging stores and agent-turn coordinator mounted beside the API router when present. */
  public record Messaging(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      Environments environments,
      RunnerRouter.Tunnel tunnel,
      Automation automation,
      PortalsAndDocs portalsAndDocs,
      String apnsTopic,
      RunnerRouter.LocalHost localHost) {

    public Messaging(
        MessagingRouter.Stores stores,
        MessagingRouter.Turns turns,
        Environments environments,
        RunnerRouter.Tunnel tunnel,
        Automation automation,
        PortalsAndDocs portalsAndDocs) {
      this(
          stores,
          turns,
          environments,
          tunnel,
          automation,
          portalsAndDocs,
          null,
          RunnerRouter.LocalHost.none());
    }

    public Messaging {
      Objects.requireNonNull(stores, "stores");
      Objects.requireNonNull(turns, "turns");
      Objects.requireNonNull(environments, "environments");
      Objects.requireNonNull(tunnel, "tunnel");
      Objects.requireNonNull(automation, "automation");
      Objects.requireNonNull(portalsAndDocs, "portalsAndDocs");
      Objects.requireNonNull(localHost, "localHost");
    }

    public Messaging withApnsTopic(String topic) {
      return new Messaging(
          stores, turns, environments, tunnel, automation, portalsAndDocs, topic, localHost);
    }

    public Messaging withLocalHost(RunnerRouter.LocalHost host) {
      return new Messaging(
          stores, turns, environments, tunnel, automation, portalsAndDocs, apnsTopic, host);
    }

    public static Messaging of(MessagingRouter.Stores stores) {
      return of(stores, MessagingRouter.Turns.none(stores), Environments.withoutEngine(stores));
    }

    public static Messaging of(
        MessagingRouter.Stores stores, MessagingRouter.Turns turns, Environments environments) {
      return new Messaging(
          stores,
          turns,
          environments,
          RunnerRouter.Tunnel.none(),
          Automation.open(stores),
          PortalsAndDocs.of(stores, turns));
    }

    public static Messaging of(
        MessagingRouter.Stores stores,
        MessagingRouter.Turns turns,
        Environments environments,
        RunnerRouter.Tunnel tunnel) {
      return new Messaging(
          stores,
          turns,
          environments,
          tunnel,
          Automation.open(stores),
          PortalsAndDocs.of(stores, turns));
    }

    public static Messaging of(
        MessagingRouter.Stores stores,
        MessagingRouter.Turns turns,
        Environments environments,
        Automation automation) {
      return new Messaging(
          stores,
          turns,
          environments,
          RunnerRouter.Tunnel.none(),
          automation,
          PortalsAndDocs.of(stores, turns));
    }

    public static Messaging of(
        MessagingRouter.Stores stores,
        MessagingRouter.Turns turns,
        Environments environments,
        PortalsAndDocs portalsAndDocs) {
      return new Messaging(
          stores,
          turns,
          environments,
          RunnerRouter.Tunnel.none(),
          Automation.open(stores),
          portalsAndDocs);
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
  private final MessagingRouter messagingRouter;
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
    this(
        host,
        port,
        operations,
        auth,
        listeningDir,
        passkeyHandler,
        rateLimits,
        network,
        messaging,
        List.of());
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
      Optional<Messaging> messaging,
      List<String> appleAppIds)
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
      var auto = mounted.automation();
      streamHandler = new StreamHandler(mounted.stores(), auth, rateLimits);
      var capabilities =
          new CapabilitiesRouter(
              mounted.stores().fdes(), auto.skills(), mounted.stores().db(), auth, rateLimits);
      var connectorDeps =
          auto.connectors() != null ? auto.connectors() : Connectors.open(mounted.stores());
      var healthChecker =
          connectorDeps.healthChecker() != null
              ? connectorDeps.healthChecker()
              : new ConnectorHealthChecker(
                  connectorDeps.store(),
                  connectorDeps.oauthApps(),
                  connectorDeps.oauthClient(),
                  new CustomMcpConnectorProvider(),
                  mounted.stores().clock());
      var connectorsRouter =
          new ConnectorsRouter(
              mounted.stores().fdes(),
              connectorDeps.oauthApps(),
              connectorDeps.store(),
              connectorDeps.oauthClient(),
              connectorDeps.pendingOAuth(),
              connectorDeps.defaultOrigin(),
              healthChecker,
              auth,
              rateLimits);
      var routineRunner =
          new RoutineRunner(
              auto.routines(),
              mounted.stores().threads(),
              mounted.stores().messages(),
              mounted.stores().agents(),
              mounted.turns()::posted,
              auto.wakes(),
              mounted.stores().clock());
      var routines =
          new RoutinesRouter(
              mounted.stores().db(),
              mounted.stores().fdes(),
              auto.routines(),
              auto.triggers(),
              new RoutineGrantStore(mounted.stores().db(), mounted.stores().clock()),
              routineRunner,
              mounted.stores().clock(),
              auth,
              rateLimits,
              auto.webhookLimiter());
      var tracesRouter =
          new TracesRouter(
              mounted.stores().db(),
              mounted.stores().fdes(),
              mounted.stores().threads(),
              auto.traces(),
              auth,
              rateLimits);
      var channelSetup =
          new ChannelSetupEndpoints(
              mounted.stores(), mounted.environments(), auto.skills(), connectorDeps.store());
      var messagingRouter =
          new MessagingRouter(
              mounted.stores(),
              mounted.turns(),
              mounted.environments(),
              network.terminal(),
              network.remoteTerminal(),
              network.terminalAttentionCount(),
              auth,
              rateLimits,
              exchange -> {
                var delegated = capabilities.tryDispatchAuthenticated(exchange);
                if (delegated != null) {
                  return delegated;
                }
                delegated = connectorsRouter.tryDispatchAuthenticated(exchange);
                return delegated != null
                    ? delegated
                    : channelSetup.tryDispatchAuthenticated(exchange);
              });
      var artifactStore =
          new ArtifactStore(
              mounted.stores().db(),
              new BlobStore(mounted.stores().db()),
              mounted.stores().streamLog(),
              mounted.stores().clock());
      var connectorRouter =
          new ConnectorRouter(
              connectorDeps.store(), connectorDeps.oauthApps(), connectorDeps.oauthClient());
      var artifactsService =
          new ArtifactsService(
              mounted.stores(),
              mounted.turns(),
              mounted.portalsAndDocs().backend(),
              artifactStore,
              connectorRouter);
      var artifactsRouter =
          new ArtifactsRouter(artifactsService, mounted.stores().fdes(), auth, rateLimits);
      var knowledgeRouter = KnowledgeRouter.of(mounted.stores(), auth, rateLimits);
      var portalsAndDocsRouter =
          new PortalsAndDocsRouter(
              mounted.portalsAndDocs(),
              artifactsService,
              mounted.stores().fdes(),
              auth,
              rateLimits,
              messagingRouter);
      var devicesRouter =
          new DevicesRouter(
              mounted.stores().devices(),
              mounted.stores().fdes(),
              auth,
              rateLimits,
              mounted.apnsTopic());
      var templatesRouter =
          new TemplatesRouter(
              mounted.environments().named(),
              mounted.stores().fdes(),
              network.terminal(),
              auth,
              rateLimits);
      this.messagingRouter = messagingRouter;
      serveMessaging(
          messagingRouter,
          portalsAndDocsRouter,
          artifactsRouter,
          knowledgeRouter,
          devicesRouter,
          templatesRouter,
          new RunnerRouter(
              mounted.stores().runners(),
              mounted.stores().fdes(),
              mounted.tunnel(),
              mounted.localHost(),
              auth,
              rateLimits),
          routines,
          tracesRouter,
          capabilities,
          connectorsRouter,
          streamHandler,
          apiRouter);
      tables.add(channelSetup);
    } else {
      streamHandler = null;
      messagingRouter = null;
    }
    if (passkeyHandler != null) {
      serve("/v1/auth", passkeyHandler, rateLimits::wrap);
      var pages = new WebauthnPageHandler();
      serve("/login", pages, rateLimits::wrap);
      serve("/enroll", pages, rateLimits::wrap);
    }
    serve(WellKnownHandler.AASA_PATH, new WellKnownHandler(appleAppIds), rateLimits::wrapPublic);
    server.setExecutor(executor);
  }

  private void serveMessaging(
      MessagingRouter messaging,
      PortalsAndDocsRouter portalsAndDocs,
      ArtifactsRouter artifacts,
      KnowledgeRouter knowledge,
      DevicesRouter devices,
      TemplatesRouter templates,
      RunnerRouter runners,
      RoutinesRouter routines,
      TracesRouter traces,
      CapabilitiesRouter capabilities,
      ConnectorsRouter connectors,
      StreamHandler stream,
      ApiRouter api) {
    serve("/v1/me/", api, UnaryOperator.identity());
    serve("/v1/me", messaging, UnaryOperator.identity());
    serve("/v1/me/devices", devices, UnaryOperator.identity());
    serve("/v1/server", messaging, UnaryOperator.identity());
    serve("/v1/people", messaging, UnaryOperator.identity());
    serve("/v1/company", messaging, UnaryOperator.identity());
    serve("/v1/agents/", messaging, UnaryOperator.identity());
    serve("/v1/tasks", messaging, UnaryOperator.identity());
    serve("/v1/running", messaging, UnaryOperator.identity());
    serve("/v1/search", messaging, UnaryOperator.identity());
    serve("/v1/terminals", messaging, UnaryOperator.identity());
    serve("/v1/channels", messaging, UnaryOperator.identity());
    serve("/v1/threads", portalsAndDocs, UnaryOperator.identity());
    serve("/v1/artifacts", artifacts, UnaryOperator.identity());
    serve("/v1/knowledge", knowledge, UnaryOperator.identity());
    serve("/v1/inbox", messaging, UnaryOperator.identity());
    serve("/v1/templates", templates, UnaryOperator.identity());
    serve("/v1/runners", runners, UnaryOperator.identity());
    serve("/v1/routines", routines, UnaryOperator.identity());
    serve("/v1/webhooks/routines", routines, UnaryOperator.identity());
    serve("/v1/webhooks/triggers", routines, UnaryOperator.identity());
    serve("/v1/traces", traces, UnaryOperator.identity());
    serve("/v1/skills", capabilities, UnaryOperator.identity());
    serve("/v1/me/skills", capabilities, UnaryOperator.identity());
    serve("/v1/integrations", capabilities, UnaryOperator.identity());
    serve("/v1/connectors", connectors, UnaryOperator.identity());
    serve("/v1/me/connectors", connectors, UnaryOperator.identity());
    serve("/v1/plugins", connectors, UnaryOperator.identity());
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
    if (messagingRouter != null) {
      messagingRouter.close();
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
