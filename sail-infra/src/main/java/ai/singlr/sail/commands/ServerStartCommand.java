/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.DefaultTemplateWarmer;
import ai.singlr.sail.api.Environments;
import ai.singlr.sail.api.LocalComputeHost;
import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.api.PortalsAndDocs;
import ai.singlr.sail.api.RateLimitGate;
import ai.singlr.sail.api.RoutineScheduler;
import ai.singlr.sail.api.SailApiServer;
import ai.singlr.sail.api.SailOperations;
import ai.singlr.sail.api.SessionAwareAuth;
import ai.singlr.sail.api.SwitchPass;
import ai.singlr.sail.api.TerminalTickets;
import ai.singlr.sail.api.ThreadTurnsOnTheBox;
import ai.singlr.sail.api.TokenAuth;
import ai.singlr.sail.api.WebauthnAuthHandler;
import ai.singlr.sail.auth.EnrollmentService;
import ai.singlr.sail.auth.PasskeyService;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.config.TrustedProxies;
import ai.singlr.sail.config.WebauthnConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BindPolicy;
import ai.singlr.sail.engine.BoxIdentity;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerSetupSweep;
import ai.singlr.sail.engine.GracefulShutdown;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.mainloop.EventTriggerDispatcher;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineSeeder;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.BoxDatabase;
import ai.singlr.sail.store.EnrollmentTicketStore;
import ai.singlr.sail.store.ExpiredRowSweeper;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.PendingChallengeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import ai.singlr.sail.webauthn.RelyingParty;
import java.io.IOException;
import java.nio.file.Files;
import java.time.Duration;
import java.util.List;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Option;

/**
 * Starts the control-plane server. The security boundary for plaintext HTTP is the bind address,
 * which defaults to loopback. Binding a non-loopback address exposes the API to the network over
 * plaintext HTTP and must be opted into explicitly (put it behind a TLS reverse proxy).
 */
@Command(
    name = "start",
    description = "Start the Sail control plane server.",
    mixinStandardHelpOptions = true)
public final class ServerStartCommand implements Runnable {

  /** How often chat sessions and thread turns are held to their idle window and lifetime. */
  private static final Duration CHAT_SWEEP = Duration.ofSeconds(10);

  @Option(
      names = "--host",
      description = "Host to bind. Defaults to loopback; use 0.0.0.0 to expose on the network.",
      defaultValue = "127.0.0.1")
  private String host;

  @Option(names = "--port", description = "Port to bind.", defaultValue = "7070")
  private int port;

  @Option(
      names = "--runner-port",
      description =
          "Port for the outbound runner WebSocket reverse tunnel (0 disables the runner tunnel).",
      defaultValue = "0")
  private int runnerPort;

  @Option(
      names = "--portal-port",
      description =
          "Port for the pure-JDK NIO portal door supporting native WebSockets, SSE, and wildcard"
              + " subdomains (0 disables the dedicated portal door).",
      defaultValue = "0")
  private int portalPort;

  @Option(
      names = "--portal-domain",
      description =
          "Optional wildcard base domain for subdomain portals (e.g. portals.example.com)."
              + " Overrides host.yaml portal_domain.")
  private String portalDomain;

  @Option(
      names = "--allow-remote",
      description =
          "Permit binding a non-loopback address. The API is plaintext HTTP; only expose it behind"
              + " a TLS reverse proxy with restricted access.")
  private boolean allowRemote;

  @Option(
      names = "--rp-id",
      description =
          "WebAuthn Relying Party ID for passkey login (the registrable domain the proxy serves)."
              + " Overrides the host.yaml webauthn block.")
  private String rpId;

  @Option(
      names = "--rp-name",
      description = "Human-facing Relying Party name shown during passkey enrollment.")
  private String rpName;

  @Option(
      names = "--origin",
      description =
          "Allowed passkey origin (e.g. https://sail.example.dev). Repeatable. Overrides the"
              + " host.yaml webauthn origins.")
  private List<String> origins;

  @Option(
      names = "--apple-app-id",
      description =
          "Apple Associated Domains app identifier for /.well-known/apple-app-site-association"
              + " (e.g. 5PBCN46VSQ.sh.standardapplied.sail). Repeatable.")
  private List<String> appleAppIds;

  @Option(
      names = "--trusted-proxy",
      description =
          "Trusted reverse-proxy IP or CIDR (e.g. 127.0.0.1/8, ::1/128) allowed to set"
              + " X-Forwarded-For, CF-Connecting-IP, and X-Forwarded-Proto. Repeatable.")
  private List<String> trustedProxyCidrs;

  @Option(
      names = "--max-computers",
      defaultValue = "16",
      description = "Maximum concurrent local sandboxes reported for this server (1-1024).")
  private int maxComputers = RunnerStore.DEFAULT_MAX_COMPUTERS;

  static final class ApnsOptions {
    @Option(names = "--apns-key-id", description = "10-character Apple APNs signing key ID.")
    String keyId;

    @Option(names = "--apns-team-id", description = "10-character Apple Developer Team ID.")
    String teamId;

    @Option(names = "--apns-key-path", description = "Path to the Apple APNs .p8 private key file.")
    String keyPath;

    @Option(names = "--apns-topic", description = "APNs bundle identifier topic.")
    String topic;
  }

  @picocli.CommandLine.Mixin private ApnsOptions apns = new ApnsOptions();

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  /**
   * Serves the box with no commit announcer bound to the databases it opens: its streams watch this
   * process's own commits, and an announcement to itself would only wake them twice.
   */
  private void execute() throws Exception {
    serve();
  }

  /** The server's operations, closed by {@code shutdown}. */
  static SailOperations operations(Sqlite db, GracefulShutdown shutdown) {
    var operations = OperationsFactory.create(db, new ShellExecutor(false), new PtyHostYield());
    shutdown.register(operations);
    return operations;
  }

  private Void serve() throws Exception {
    BindPolicy.requireBindable(host, allowRemote);
    var listen = ListenConfig.load();
    var privateApi = listen.apiAddress();
    var terminal = listen.terminalAddress();
    var dbPath = SailPaths.controlPlaneDb();
    SailPaths.ensureDataDir(dbPath.getParent());

    var db = Sqlite.open(dbPath);
    var shutdown = new GracefulShutdown().register(db);
    Runtime.getRuntime().addShutdownHook(new Thread(shutdown::shutdown, "sail-shutdown"));
    BoxDatabase.prepare(db)
        .ifPresent(copy -> System.out.println(Ansi.AUTO.string(MigrateCommand.copied(copy))));

    var tokenStore = new TokenStore(db);
    var configPath = SailPaths.clientConfigPath();
    try {
      HostToken.said(HostToken.ensure(tokenStore, configPath), configPath, BoxIdentity.handle())
          .ifPresent(
              said -> {
                System.out.println(Ansi.AUTO.string("  @|green ✓|@ " + said));
                System.out.println();
              });
    } catch (Exception e) {
      System.err.println("  API token in " + configPath + " not checked: " + e.getMessage());
    }

    var projectStore = new ProjectStore(db);
    var operations = operations(db, shutdown);
    shutdown.register(operations.chats());

    var webauthn = resolveWebauthn();
    var trustedProxies = resolveTrustedProxies();
    var rateLimits = RateLimitGate.withTrustedProxies(trustedProxies);
    var configured = webauthn.isConfigured();
    var publicHttpsOrigin = PublicTunnelUrls.firstHttpsOrigin(webauthn);
    var passkeyService = configured ? buildPasskeyService(db, webauthn) : null;
    var enrollment =
        configured ? new EnrollmentService(new EnrollmentTicketStore(db), new FdeStore(db)) : null;
    var roster = new FdeStore(db);
    var roles = new RoleRule(BoxIdentity::handle, roster);
    var auth =
        new SessionAwareAuth(new AuthSessionStore(db), roles, new TokenAuth(tokenStore, roles));
    var passkeyHandler =
        new WebauthnAuthHandler(
            passkeyService, enrollment, auth, configured ? webauthn.origins() : null);

    var messaging = MessagingRouter.Stores.open(db);
    var serverRunners =
        ServerRunners.boot(
            host,
            runnerPort,
            messaging.runners(),
            shutdown,
            terminal.orElse(null),
            publicHttpsOrigin,
            rateLimits);
    var shell = new ShellExecutor(false);
    var automation = SailApiServer.Automation.open(messaging);
    if (configured && !webauthn.origins().isEmpty()) {
      automation =
          automation.withConnectors(
              automation.connectors().withDefaultOrigin(webauthn.origins().getFirst()));
    }
    var environmentBox = operations.environmentBox();
    var wakeThread = new AtomicReference<Consumer<String>>(id -> {});
    var wakeSpawnedChild = new AtomicReference<BiConsumer<String, String>>((id, owner) -> {});
    var defaultWarmer =
        DefaultTemplateWarmer.onTheBox(
            db, messaging, projectStore, environmentBox, id -> wakeThread.get().accept(id));
    var machines = operations.threadMachines(defaultWarmer::isWarming);
    var companyDocuments =
        new ai.singlr.sail.runner.CompositeDocumentBackend(
            new ai.singlr.sail.engine.IncusDocumentBackend(shell),
            messaging.runners(),
            serverRunners.registry());
    var mainLoop =
        ServerMainLoop.open(
            messaging,
            automation,
            shell,
            companyDocuments,
            SailPaths.locksDir(),
            SailPaths.companySocketsHostDir(),
            SailPaths.tracesDir(),
            (childId, ownerId) -> wakeSpawnedChild.get().accept(childId, ownerId));
    serverRunners
        .registry()
        .setReverseRpcHandler(
            (runnerId, method, params) -> {
              if ("company.call".equals(method)) {
                return mainLoop.handleRemoteCompanyCall(messaging.runners(), runnerId, params);
              }
              if ("terminal.event".equals(method)) {
                return ServerRunners.handleRemoteTerminalEvent(messaging, runnerId, params);
              }
              if ("auth.capture".equals(method)) {
                return ServerRunners.handleRemoteAuthCapture(messaging, runnerId, params);
              }
              throw new UnsupportedOperationException("Unsupported reverse runner RPC: " + method);
            });
    var apiAutomation = automation.withTraces(mainLoop.traces());
    var threadTurns =
        ThreadTurnsOnTheBox.open(
            messaging,
            operations.chats(),
            db,
            new BoxInstances(shell),
            machines,
            serverRunners.registry(),
            apiAutomation,
            shell,
            mainLoop.lifecycle(),
            mainLoop.companySocketResolver());
    wakeThread.set(threadTurns::wake);
    wakeSpawnedChild.set((childId, ownerId) -> threadTurns.posted(childId, ownerId, false));
    var wakeWorker =
        mainLoop.createWakeWorker(threadTurns, "sail-server-" + ProcessHandle.current().pid());
    shutdown.register(mainLoop).register(wakeWorker).register(threadTurns);
    var environments = Environments.onTheBox(messaging, environmentBox, threadTurns::wake);
    var effectivePortalDomain = resolvePortalDomain();
    if (portalPort < 0 || portalPort > 65535) {
      throw new IllegalArgumentException(
          "Invalid --portal-port: " + portalPort + ". Expected 0 (disabled) or 1..65535.");
    }
    var portalsAndDocs =
        PortalsAndDocs.onTheBox(
            messaging, threadTurns, shell, roles, serverRunners.registry(), effectivePortalDomain);
    var portalDoor =
        portalPort > 0
            ? portalsAndDocs.createTcpDoor(
                new java.net.InetSocketAddress(host, portalPort), webauthn.origins(), rateLimits)
            : null;
    shutdown.register(portalsAndDocs::closePool);
    if (portalDoor != null) {
      shutdown.register(portalDoor);
    }
    RoutineSeeder.seedForDefaultChannel(db, messaging.clock().instant());
    var routineRunner =
        new RoutineRunner(
            apiAutomation.routines(),
            messaging.threads(),
            messaging.messages(),
            messaging.agents(),
            threadTurns::posted,
            apiAutomation.wakes(),
            messaging.clock());
    var routineScheduler =
        new RoutineScheduler(
            apiAutomation.routines(),
            apiAutomation.triggers(),
            routineRunner,
            messaging.clock(),
            4);
    var eventTriggers =
        new EventTriggerDispatcher(
            apiAutomation.triggers(), messaging.threads(), routineRunner, messaging.clock());
    var pushWiring =
        ServerPush.wire(
            apns.keyId,
            apns.teamId,
            apns.keyPath,
            apns.topic,
            messaging,
            serverRunners.remoteTerminal(),
            eventTriggers,
            portalsAndDocs,
            shutdown);
    var apnsTopicBanner = pushWiring.apnsTopic();
    var terminalWsUrl = runnerPort > 0 ? PublicTunnelUrls.terminalWsUrl(publicHttpsOrigin) : null;
    var server =
        new SailApiServer(
            host,
            port,
            operations,
            auth,
            SailPaths.apiSocketPath(),
            passkeyHandler,
            rateLimits,
            new SailApiServer.PrivateNetwork(
                privateApi,
                terminal.map(
                    address -> new TerminalTickets(new PtyHostDoor(), address, terminalWsUrl)),
                serverRunners.remoteTerminal(),
                pushWiring.terminalAttentionCount()),
            Optional.of(
                new SailApiServer.Messaging(
                    messaging,
                    threadTurns,
                    environments,
                    serverRunners.tunnel(),
                    apiAutomation,
                    portalsAndDocs,
                    apnsTopicBanner.orElse(null),
                    LocalComputeHost.onThisBox(new ShellExecutor(false), maxComputers))),
            webauthn.resolvedAppleAppIds());
    var sweeper = new ExpiredRowSweeper(dbPath);
    shutdown.register(eventTriggers).register(routineScheduler).register(server).register(sweeper);
    try {
      var cut = operations.chats().start(CHAT_SWEEP);
      if (cut > 0) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|green ✓|@ Closed "
                    + cut
                    + " chat turn(s) the restart cut; each resumes on its next message"));
      }
      server.start();
      if (portalDoor != null) {
        portalDoor.start();
      }
      threadTurns.recover();
      automation.routines().recoverStaleRuns(messaging.clock().instant());
      operations.chats().deliverWaiting();
      threadTurns.start(CHAT_SWEEP);
      routineScheduler.start();
      wakeWorker.start();
      sweeper.start();
      var refreshed =
          ContainerSetupSweep.sweep(
              new ShellExecutor(false),
              projectStore.list().stream().map(ProjectStore.ProjectRow::name).toList());
      if (refreshed > 0) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|green ✓|@ Refreshed sail helpers in " + refreshed + " running container(s)"));
      }
      shutdown.register(operations.cleanCutTemplateBuilds());
      shutdown.register(SwitchPass.onTheBox(db, messaging, machines.people()).start());
      shutdown.register(environments.start());
      shutdown.register(defaultWarmer);
      defaultWarmer.start();
      System.out.println(
          Ansi.AUTO.string(
              "  @|green ✓|@ Sail server listening on http://" + host + ":" + server.port()));
      privateApi.ifPresent(
          address ->
              System.out.println(
                  Ansi.AUTO.string(
                      "    @|faint Also serving http://"
                          + ListenConfig.hostPort(address)
                          + " ('"
                          + ListenConfig.API
                          + "') once that address is up|@")));
      terminal.ifPresent(
          address ->
              System.out.println(
                  Ansi.AUTO.string(
                      "    @|faint Terminal tickets are presented at "
                          + ListenConfig.hostPort(address)
                          + "|@")));
      serverRunners
          .connectUrl()
          .ifPresent(
              url ->
                  System.out.println(
                      Ansi.AUTO.string("    @|faint Runner tunnel listening on " + url + "|@")));
      if (portalDoor != null) {
        System.out.println(
            Ansi.AUTO.string(
                "    @|faint Portal door listening on http://"
                    + host
                    + ":"
                    + portalDoor.port()
                    + (effectivePortalDomain != null
                        ? " (wildcard *." + effectivePortalDomain + ")"
                        : "")
                    + "|@"));
      }
      if (webauthn.isConfigured()) {
        System.out.println(
            Ansi.AUTO.string("    @|faint Passkey login enabled for " + webauthn.rpId() + "|@"));
        if (publicHttpsOrigin != null && trustedProxies.isEmpty()) {
          System.out.println(
              Ansi.AUTO.string(
                  "  @|yellow ⚠|@ Passkey origin is https:// but trusted_proxies is empty; set"
                      + " trusted-proxies (e.g. 127.0.0.1/8,::1/128) behind Caddy so per-client"
                      + " rate limits use real client IPs."));
        }
      }
      apnsTopicBanner.ifPresent(
          topic ->
              System.out.println(
                  Ansi.AUTO.string(
                      "    @|faint Push notifications (APNs) enabled for " + topic + "|@")));
      if (!BindPolicy.isLoopback(host)) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|yellow ⚠|@ Bound to a non-loopback address over plaintext HTTP. Put this"
                    + " behind a TLS reverse proxy and restrict network access."));
      }
      System.out.println(Ansi.AUTO.string("    @|faint Database: " + dbPath + "|@"));
      System.out.println(Ansi.AUTO.string("    @|faint Press Ctrl+C to stop.|@"));
      new CountDownLatch(1).await();
    } finally {
      shutdown.shutdown();
    }
    return null;
  }

  private String resolvePortalDomain() throws IOException {
    String raw = null;
    if (portalDomain != null && !portalDomain.isBlank()) {
      raw = portalDomain.strip();
    } else {
      var hostConfigPath = SailPaths.hostConfigPath();
      if (Files.exists(hostConfigPath)) {
        raw = HostYaml.fromMap(YamlUtil.parseFile(hostConfigPath)).portalDomain();
      }
    }
    if (raw == null || raw.isBlank()) {
      return null;
    }
    var normalized = ai.singlr.sail.api.PortalSubdomain.normalizeDomain(raw);
    if (normalized == null) {
      throw new IllegalArgumentException(
          "Invalid portal-domain: '"
              + raw
              + "'. Expected a lowercase DNS domain (e.g. portals.example.com).");
    }
    return normalized;
  }

  private TrustedProxies resolveTrustedProxies() throws IOException {
    if (trustedProxyCidrs != null && !trustedProxyCidrs.isEmpty()) {
      return TrustedProxies.parse(trustedProxyCidrs);
    }
    var hostConfigPath = SailPaths.hostConfigPath();
    return Files.exists(hostConfigPath)
        ? HostYaml.fromMap(YamlUtil.parseFile(hostConfigPath)).trustedProxies()
        : TrustedProxies.none();
  }

  private WebauthnConfig resolveWebauthn() throws Exception {
    var hostConfigPath = SailPaths.hostConfigPath();
    var base =
        Files.exists(hostConfigPath)
            ? HostYaml.fromMap(YamlUtil.parseFile(hostConfigPath)).webauthn()
            : WebauthnConfig.disabled();
    return new WebauthnConfig(
        rpId != null ? rpId : base.rpId(),
        rpName != null ? rpName : base.rpName(),
        origins != null && !origins.isEmpty() ? origins : base.origins(),
        base.sessionTtlHours(),
        appleAppIds != null && !appleAppIds.isEmpty() ? appleAppIds : base.appleAppIds());
  }

  private static PasskeyService buildPasskeyService(Sqlite db, WebauthnConfig webauthn) {
    var relyingParty =
        new RelyingParty(
            webauthn.rpId(), webauthn.resolvedRpName(), Set.copyOf(webauthn.origins()));
    return new PasskeyService(
        relyingParty,
        new FdeStore(db),
        new WebauthnCredentialStore(db),
        new AuthSessionStore(db),
        new PendingChallengeStore(db),
        webauthn.sessionTtl());
  }

  /** The runner's terminal host, asked on its unix socket for the caller of an API request. */
  private static final class PtyHostDoor implements TerminalTickets.Host {
    @Override
    public PtyMessage ticket(
        String credential, PtyMessage.TicketAction action, String target, String workspace)
        throws IOException {
      return SessionClient.ticket(SailPaths.ptySocketPath(), credential, action, target, workspace);
    }

    @Override
    public PtyMessage sessions(String credential) throws IOException {
      return SessionClient.sessionsFor(SailPaths.ptySocketPath(), credential);
    }

    @Override
    public ai.singlr.sail.api.GuidedSignInPty.WireStream openSignInStream(String credential)
        throws IOException {
      return SessionClient.openSignInStream(SailPaths.ptySocketPath(), credential);
    }
  }
}
