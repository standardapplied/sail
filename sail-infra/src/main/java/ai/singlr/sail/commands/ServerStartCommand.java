/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.CatalogNotificationsResolver;
import ai.singlr.sail.api.DefaultTemplateWarmer;
import ai.singlr.sail.api.Environments;
import ai.singlr.sail.api.Event;
import ai.singlr.sail.api.EventBus;
import ai.singlr.sail.api.EventRetentionSweeper;
import ai.singlr.sail.api.EventSubscriber;
import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.api.MissedStopReconciler;
import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.api.ProjectReader;
import ai.singlr.sail.api.PtyEventBridge;
import ai.singlr.sail.api.RateLimitGate;
import ai.singlr.sail.api.ReviewWiring;
import ai.singlr.sail.api.RoomWakeReactor;
import ai.singlr.sail.api.RunActivityStamper;
import ai.singlr.sail.api.RunPresenceEmitter;
import ai.singlr.sail.api.RunTracker;
import ai.singlr.sail.api.SailApiServer;
import ai.singlr.sail.api.SailOperations;
import ai.singlr.sail.api.SessionAwareAuth;
import ai.singlr.sail.api.SlackReactor;
import ai.singlr.sail.api.SpecStoreAuditPersister;
import ai.singlr.sail.api.SwitchPass;
import ai.singlr.sail.api.SyncRequest;
import ai.singlr.sail.api.SyncScheduler;
import ai.singlr.sail.api.TerminalTickets;
import ai.singlr.sail.api.ThreadTurnsOnTheBox;
import ai.singlr.sail.api.TokenAuth;
import ai.singlr.sail.api.WatcherCoverage;
import ai.singlr.sail.api.WatcherRearmer;
import ai.singlr.sail.api.WebauthnAuthHandler;
import ai.singlr.sail.auth.EnrollmentService;
import ai.singlr.sail.auth.PasskeyService;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.config.WebauthnConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BindPolicy;
import ai.singlr.sail.engine.BoxCredentialFile;
import ai.singlr.sail.engine.BoxIdentity;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerSetupSweep;
import ai.singlr.sail.engine.FileMutex;
import ai.singlr.sail.engine.GracefulShutdown;
import ai.singlr.sail.engine.HostInfo;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.engine.NodeIdentity;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.WatcherSpawner;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.BoxCredentialStore;
import ai.singlr.sail.store.BoxDatabase;
import ai.singlr.sail.store.EnrollmentTicketStore;
import ai.singlr.sail.store.EventStore;
import ai.singlr.sail.store.ExpiredRowSweeper;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessageStore;
import ai.singlr.sail.store.PendingChallengeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.ReviewStore;
import ai.singlr.sail.store.RoomStore;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SlackThreadStore;
import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StuckSpecReconciler;
import ai.singlr.sail.store.TokenStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import ai.singlr.sail.webauthn.RelyingParty;
import java.io.IOException;
import java.nio.file.Files;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import java.util.function.Predicate;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Option;

/**
 * Starts the control-plane server. The API is a single-trust-level surface: every issued token is a
 * full-access operator credential (there is no role separation), and it can dispatch agents — which
 * is code execution inside project containers. The security boundary is therefore the bind address,
 * which defaults to loopback. Binding a non-loopback address exposes that surface to the network
 * over plaintext HTTP and must be opted into explicitly (put it behind a TLS reverse proxy).
 */
@Command(
    name = "start",
    description = "Start the Sail control plane server.",
    mixinStandardHelpOptions = true)
public final class ServerStartCommand implements Runnable {

  /** How often live members are held to their lanes' idle window and lifetime. */
  private static final Duration LIVE_MEMBER_SWEEP = Duration.ofSeconds(10);

  @Option(
      names = "--host",
      description = "Host to bind. Defaults to loopback; use 0.0.0.0 to expose on the network.",
      defaultValue = "127.0.0.1")
  private String host;

  @Option(names = "--port", description = "Port to bind.", defaultValue = "7070")
  private int port;

  @Option(
      names = "--allow-remote",
      description =
          "Permit binding a non-loopback address. The API is plaintext HTTP and any token can"
              + " dispatch agents; only expose it behind a TLS reverse proxy with restricted access.")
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

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  /**
   * Serves the box with no commit announcer bound to the databases it opens: its streams watch this
   * process's own commits, and an announcement to itself would only wake them twice.
   */
  private void execute() throws Exception {
    Runnable none = () -> {};
    ScopedValue.where(Sqlite.ANNOUNCING, none).call(this::serve);
  }

  /**
   * The server's operations, closed by {@code shutdown}: their sync publishes this box's events to
   * its own API over HTTP, on a client held until they close.
   */
  static SailOperations operations(Sqlite db, EventBus bus, GracefulShutdown shutdown) {
    var operations =
        OperationsFactory.create(
            db, new ShellExecutor(false), bus, SyncScheduler.disabled(), new PtyHostYield());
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
      HostToken.said(HostToken.ensure(tokenStore, configPath), configPath, BoxIdentity.config())
          .ifPresent(
              said -> {
                System.out.println(Ansi.AUTO.string("  @|green ✓|@ " + said));
                System.out.println();
              });
    } catch (Exception e) {
      System.err.println("  API token in " + configPath + " not checked: " + e.getMessage());
    }
    var specStore = new SpecStore(db);
    var roomStore = new RoomStore(db);
    var eventStore = new EventStore(db);
    var bus = new EventBus();
    var persister = new SpecStoreAuditPersister(eventStore);
    var reviewStore = new ReviewStore(db);
    var runStore = new RunStore(db);
    var messageStore = new MessageStore(db);
    var projectStore = new ProjectStore(db);
    var boxCredentialStore = new BoxCredentialStore(db);
    try (var rounds = FileMutex.holdRounds(db.path())) {
      provisionBoxCredential(boxCredentialStore);
    }
    var operations = operations(db, bus, shutdown);
    var syncScheduler =
        NodeSync.serverScheduler(
            HostSync::config,
            System.getenv(),
            () -> {
              var round = operations.sync(new SyncRequest(null));
              System.out.println(SyncCommand.render(round, false, Remedy::plain));
            });
    operations.useSyncScheduler(syncScheduler);
    shutdown.register(syncScheduler);
    var reader = ProjectReader.ofCatalog(projectStore);
    var notifications = new CatalogNotificationsResolver(reader);
    var reviewController =
        ReviewWiring.controller(
                specStore,
                reviewStore,
                runStore,
                bus,
                ReviewWiring.definitions(reader),
                operations.reviewLanes(),
                syncScheduler::afterWrite,
                NodeIdentity::handle)
            .useMessages(messageStore);
    bus.subscribe(
        new RunTracker(runStore, operations.runReports(), syncScheduler, NodeIdentity::handle));
    bus.subscribe(new RunActivityStamper(runStore));
    var roomWake =
        new RoomWakeReactor(
            specStore,
            roomStore,
            runStore,
            messageStore,
            NodeIdentity::handle,
            (project, specId) -> operations.startRoomRun(project, specId, NodeIdentity.handle()),
            operations::guardRoomRun,
            operations.liveMembers());
    bus.subscribe(roomWake);
    roomWake.startSweep(Duration.ofSeconds(60));
    shutdown.register(roomWake).register(operations.liveMembers()).register(operations.chats());
    bus.subscribe(
        whileNarrating(
            SlackReactor.withDefaults(notifications, new SlackThreadStore(db), specStore),
            NodeIdentity::narrates));
    if (!NodeIdentity.narrates()) {
      System.out.println(
          Ansi.AUTO.string(
              "  @|faint Slack narration is main's job — this node's work is announced there once"
                  + " it syncs.|@"));
    }

    var webauthn = resolveWebauthn();
    var configured = webauthn.isConfigured();
    var passkeyService = configured ? buildPasskeyService(db, webauthn) : null;
    var enrollment =
        configured ? new EnrollmentService(new EnrollmentTicketStore(db), new FdeStore(db)) : null;
    var roster = new FdeStore(db);
    var roles = new RoleRule(BoxIdentity::config, roster);
    var auth =
        new SessionAwareAuth(new AuthSessionStore(db), roles, new TokenAuth(tokenStore, roles));
    var passkeyHandler =
        new WebauthnAuthHandler(
            passkeyService, enrollment, auth, configured ? webauthn.origins() : null);

    var messaging = MessagingRouter.Stores.open(db);
    var environmentBox = operations.environmentBox();
    var wakeThread = new AtomicReference<Consumer<String>>(id -> {});
    var defaultWarmer =
        DefaultTemplateWarmer.onTheBox(
            db, messaging, projectStore, environmentBox, id -> wakeThread.get().accept(id));
    var machines = operations.threadMachines(defaultWarmer::isWarming);
    var threadTurns =
        ThreadTurnsOnTheBox.open(
            messaging,
            operations.chats(),
            db,
            new BoxInstances(new ShellExecutor(false)),
            machines);
    wakeThread.set(threadTurns::wake);
    shutdown.register(threadTurns);
    var environments = Environments.onTheBox(messaging, environmentBox, threadTurns::wake);
    var server =
        new SailApiServer(
            host,
            port,
            operations,
            auth,
            bus,
            persister,
            SailPaths.apiSocketPath(),
            passkeyHandler,
            specStore,
            reviewController,
            new RateLimitGate(),
            notifications,
            operations.liveMembers()::turnState,
            new SailApiServer.PrivateNetwork(
                privateApi,
                terminal.map(address -> new TerminalTickets(new PtyHostDoor(), address))),
            Optional.of(SailApiServer.Messaging.of(messaging, threadTurns, environments)));
    var sweeper = new ExpiredRowSweeper(dbPath);
    var eventSweeper = new EventRetentionSweeper(eventStore);
    var retentionSweeper = operations.retentionSweeper();
    var ptyEventBridge = new PtyEventBridge(eventStore, bus);
    var reconciler =
        new StuckSpecReconciler(
            dbPath, StuckSpecReconciler.DEFAULT_THRESHOLD, stranded -> surface(bus, stranded));
    var reconcileShell = new ShellExecutor(false);
    var unitProbe = MissedStopReconciler.systemdUnitProbe(reconcileShell);
    var watchers = WatcherCoverage.of(new WatcherSpawner(reconcileShell, null));
    var missedStops =
        new MissedStopReconciler(
            specStore,
            runStore,
            eventStore,
            reviewStore,
            bus,
            unitProbe,
            watchers,
            NodeIdentity::handle,
            DateTimeUtils::now,
            roster,
            operations.runReports());
    var specWorkspaces = operations.specWorkspaces(NodeIdentity::handle);
    var rearmer =
        new WatcherRearmer(
            runStore,
            WatcherRearmer.systemdUnitActiveProbe(reconcileShell),
            watchers,
            NodeIdentity::handle,
            operations::relaunchWatcher);
    var presenceEmitter =
        new RunPresenceEmitter(runStore, bus, NodeIdentity::handle, DateTimeUtils::now);
    shutdown
        .register(server)
        .register(sweeper)
        .register(eventSweeper)
        .register(retentionSweeper)
        .register(ptyEventBridge)
        .register(reconciler)
        .register(missedStops)
        .register(specWorkspaces)
        .register(rearmer)
        .register(presenceEmitter);
    try {
      var cut = operations.chats().start(LIVE_MEMBER_SWEEP);
      if (cut > 0) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|green ✓|@ Closed "
                    + cut
                    + " chat turn(s) the restart cut; each resumes on its next message"));
      }
      server.start();
      threadTurns.recover();
      operations.chats().deliverWaiting();
      threadTurns.start(LIVE_MEMBER_SWEEP);
      sweeper.start();
      eventSweeper.start();
      retentionSweeper.start();
      ptyEventBridge.start(PtyEventBridge.INTERVAL);
      reconciler.start();
      var reclaimed = operations.liveMembers().reclaim(NodeIdentity.handle());
      if (reclaimed.ended() > 0) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|green ✓|@ Ended "
                    + reclaimed.ended()
                    + " live member(s) left from before the restart; each resumes on its room's"
                    + " next message"));
      }
      for (var runId : reclaimed.held()) {
        System.err.println(
            Ansi.AUTO.string(
                "  @|red ✗|@ Could not confirm that the live member of run "
                    + runId
                    + " left from before the restart has stopped, so what it reserved stays held."
                    + " Check that its container is running and reachable; the run is finished"
                    + " once the container answers that its process is gone."));
      }
      operations.liveMembers().startSweep(LIVE_MEMBER_SWEEP);
      var replayed = missedStops.sweep();
      if (replayed > 0) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|green ✓|@ Replayed " + replayed + " agent stop(s) missed while offline"));
      }
      missedStops.start();
      specWorkspaces.start();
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
      var rearmed = rearmer.rearm();
      rearmer.start();
      presenceEmitter.start();
      if (rearmed > 0) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|green ✓|@ Re-armed "
                    + rearmed
                    + " guardrail watcher(s) for agents still running unwatched"));
      }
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
      if (webauthn.isConfigured()) {
        System.out.println(
            Ansi.AUTO.string("    @|faint Passkey login enabled for " + webauthn.rpId() + "|@"));
      }
      if (!BindPolicy.isLoopback(host)) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|yellow ⚠|@ Bound to a non-loopback address over plaintext HTTP. Any holder"
                    + " of a token can dispatch agents (code execution in containers). Put this"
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

  /**
   * The eager half of credential enforcement: the ambient file every container on a node reads
   * through the shared socket mount must exist before the first interactive request, not after the
   * next sail-launched session, and on main or a standalone box none may be there at all ({@link
   * BoxCredentialFile#reconcile}). Read and issued under the box's round lock, so a handle written
   * by the CLI meanwhile ({@link ai.singlr.sail.engine.HandleChange}) is the one the credential
   * names. A node with no sync handle gets a loud note — the socket then keeps refusing interactive
   * callers, which is fail-closed, not broken.
   */
  private static void provisionBoxCredential(BoxCredentialStore store) {
    var box = NodeIdentity.config();
    if (box.isNode() && box.handle() == null) {
      System.out.println(
          Ansi.AUTO.string(
              "  @|yellow ⚠|@ "
                  + Remedy.of(
                          "No sync handle configured — interactive container sessions get no"
                              + " ambient credential ('",
                          Remedy.sail("host config set sync-handle", "<fde>"),
                          "' enables it)")
                      .plain()));
    }
    try {
      if (BoxCredentialFile.reconcile(store, box, SailPaths.apiSocketHostDir())
          == BoxCredentialFile.Outcome.PROVISIONED) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|green ✓|@ Box credential provisioned for '" + box.handle() + "'"));
      }
    } catch (IOException e) {
      System.err.println("Could not reconcile the box credential: " + e.getMessage());
    }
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
        base.sessionTtlHours());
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

  /**
   * {@code reactor}, acting only while {@code narrates} answers yes for the event at hand: sail-api
   * passes {@link NodeIdentity#narrates}, so a box that joins a main after sail-api started stops
   * posting at once, one that becomes main starts, and a file caught mid-write posts nothing.
   */
  public static EventSubscriber whileNarrating(EventSubscriber reactor, BooleanSupplier narrates) {
    return new EventSubscriber() {
      @Override
      public String name() {
        return reactor.name();
      }

      @Override
      public Predicate<Event> filter() {
        return reactor.filter();
      }

      @Override
      public void onEvent(Event event) throws Exception {
        if (narrates.getAsBoolean()) {
          reactor.onEvent(event);
        }
      }

      @Override
      public void missed() {
        reactor.missed();
      }

      @Override
      public void closed() {
        reactor.closed();
      }
    };
  }

  /**
   * Surfaces stranded specs as triage signals: a server log line and a {@code spec_stranded} event.
   */
  private static void surface(EventBus bus, List<SpecStore.SpecRow> stranded) {
    for (var s : stranded) {
      System.err.println(
          "  [reconciler] spec '"
              + s.id()
              + "' ("
              + s.project()
              + ") stranded in "
              + s.status().wire()
              + " since "
              + DateTimeUtils.format(s.updatedAt()));
      bus.publish(
          Event.of(
              s.project(),
              s.id(),
              Event.WellKnownTypes.SPEC_STRANDED,
              Event.SAIL_AGENT,
              HostInfo.hostname(),
              Map.of("status", s.status().wire(), "since", DateTimeUtils.format(s.updatedAt()))));
    }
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
  }
}
