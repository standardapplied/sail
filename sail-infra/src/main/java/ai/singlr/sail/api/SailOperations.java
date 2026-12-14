/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.ReadFilter;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.authority.MessageAuthority;
import ai.singlr.sail.authority.WriteRefused;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ComputerConfig;
import ai.singlr.sail.config.FileLimits;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.RetentionConfig;
import ai.singlr.sail.config.Spec;
import ai.singlr.sail.config.SpecCatalog;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.AgentProcess;
import ai.singlr.sail.engine.AgentReporter;
import ai.singlr.sail.engine.AgentSession;
import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.CheckedTokens;
import ai.singlr.sail.engine.CliOperator;
import ai.singlr.sail.engine.ConflictOperations;
import ai.singlr.sail.engine.ConnectEnvironment;
import ai.singlr.sail.engine.ContainerAgentProcess;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ContainerManager;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.HostInfo;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.ProjectProvisioner;
import ai.singlr.sail.engine.ProjectResourceReconciler;
import ai.singlr.sail.engine.RunPlace;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.SharedProjectFiles;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.SyncOperations;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.WatcherSpawner;
import ai.singlr.sail.engine.WorkspaceOwner;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.AttentionStore;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.BoxCredentialStore;
import ai.singlr.sail.store.ChangeLog;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.Erasure;
import ai.singlr.sail.store.EventStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.FeedFloors;
import ai.singlr.sail.store.FeedPositions;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.MessageStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.ReviewStore;
import ai.singlr.sail.store.RoomStore;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.SyncConflicts;
import ai.singlr.sail.store.SyncHealth;
import ai.singlr.sail.sync.SyncTransportException;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.Callable;
import java.util.function.BiFunction;
import java.util.function.BooleanSupplier;
import java.util.function.Function;
import java.util.function.Predicate;
import java.util.function.Supplier;
import java.util.stream.Collectors;

public final class SailOperations implements HostOperations {

  private Sqlite controlPlane;
  private AttentionStore attention;
  private SyncOperations syncOperations;
  private Clock syncClock = Clock.systemUTC();
  private volatile String lastUnrecorded;
  private Path projectsDir;
  private Runnable closeAction = () -> {};
  private HostCatalog catalog;
  private HostIdentity identity;
  private HostPty pty;
  private ChatHost chats;
  private ChatListing chatListing;
  private HostSchema schema;
  private TemplateBuildService templateBuildService;
  private final TemplateMoves templateMoves = new TemplateMoves();
  private Predicate<String> asksForCredentials = new ShellExecutor(false)::asksForCredentials;

  /** The host facets exist once the control-plane database is known; the web lane needs none. */
  public SailOperations useControlPlane(
      Sqlite db, Path projectsDir, SyncOperations syncOperations) {
    this.controlPlane = Objects.requireNonNull(db, "db");
    this.attention = new AttentionStore(db);
    this.projectsDir = Objects.requireNonNull(projectsDir, "projectsDir");
    this.syncOperations = Objects.requireNonNull(syncOperations, "syncOperations");
    this.pruner = new SpecPruner(db, eventBus, this::authoritative, DateTimeUtils::now);
    this.door = new EventDoor(db, () -> box().handle());
    this.schema = new HostLanes.Schema(db, syncOperations);
    this.catalog =
        new HostLanes.Catalog(
            db, projectStore, specStore, roomStore, schema, pruner, this::cliOperator);
    this.identity = new HostLanes.Identity(db, this::box, roles(), this::cliOperator);
    this.pty =
        new HostLanes.Pty(
            db,
            roles(),
            eventStore,
            new BoxInstances(shell),
            Workspaces.onThisBox(shell),
            ProjectReader.ofCatalog(projectStore),
            identity::workspaceOwner,
            shell);
    var chatTiming = ChatTiming.real();
    this.chats =
        new ChatHost(
            new ChatStore(db),
            new ChatLaunch(
                pty,
                new FdeStore(db),
                ProjectReader.ofCatalog(projectStore),
                chatProcesses,
                shell,
                roles(),
                Harnesses::of),
            chatTiming);
    this.chatListing = new ChatListing(new ChatStore(db), new FdeStore(db), chatTiming);
    projectSkills = new ProjectSkills(this::projectFiles);
    dispatchOps.useProjectSkills(projectSkills);
    return this;
  }

  @Override
  public String boxFde() {
    return roles().boxFde().orElse(null);
  }

  /**
   * The role rule over this box's roster, its sync configuration ({@link #box}) and its specs,
   * where a run's work lives.
   */
  private RoleRule roles() {
    return new RoleRule(this::box, fdeStore, specStore);
  }

  /**
   * This box's sync configuration, read afresh each time; a box with no control plane wired has
   * none.
   */
  private SyncConfig box() {
    return syncOperations == null ? SyncConfig.unset() : syncOperations.configuration();
  }

  /**
   * Main's daily retention and compaction over this box's database, reading the {@code retention}
   * block of {@code host.yaml} afresh at every sweep.
   */
  public RetentionSweeper retentionSweeper() {
    requireHost(controlPlane);
    return new RetentionSweeper(
        pruner, RetentionConfig::load, new BlobStore(controlPlane), this::authoritative);
  }

  /**
   * Whether this box authors erasures, sweeps retention and resolves the findings a shipped
   * follow-up was drafted from: main, or a box that syncs nobody.
   */
  private boolean authoritative() {
    return !box().isNode();
  }

  /** The operator of this box's root CLI, as {@link CliOperator} resolves it. */
  private Actor cliOperator() {
    return CliOperator.of(syncOperations.configuration(), fdeStore);
  }

  @Override
  public HostDispatching dispatching() {
    return new HostLanes.Dispatching(dispatchOps, stopOps, runStore, this::spec, shell);
  }

  @Override
  public HostCatalog catalog() {
    return requireHost(catalog);
  }

  @Override
  public HostIdentity identity() {
    return requireHost(identity);
  }

  @Override
  public HostPty pty() {
    return requireHost(pty);
  }

  @Override
  public ChatHost chats() {
    return requireHost(chats);
  }

  @Override
  public ChatListing chatListing() {
    return requireHost(chatListing);
  }

  @Override
  public HostSchema schema() {
    return requireHost(schema);
  }

  private static <T> T requireHost(T facet) {
    if (facet == null) {
      throw new IllegalStateException(
          "This operations instance has no control-plane database; open it through"
              + " OperationsFactory.");
    }
    return facet;
  }

  SailOperations closeWith(Runnable action) {
    this.closeAction = action;
    return this;
  }

  @Override
  public void close() {
    if (syncOperations != null) {
      syncOperations.close();
    }
    closeAction.run();
  }

  @Override
  public synchronized SyncReport sync(SyncRequest request) throws Exception {
    var config = syncOperations.configuration();
    var target = SyncOperations.resolveMain(request.main(), config).target();
    if (target == null) return syncOperations.sync(request);
    var health = new SyncHealth(controlPlane);
    var attemptedAt = syncClock.instant();
    SyncReport round;
    try {
      syncOperations.prepare();
      health.begin(target, attemptedAt);
      round = syncOperations.sync(request);
    } catch (Exception e) {
      var kind =
          e instanceof SyncTransportException transport
              ? transport.kind()
              : e instanceof IOException || e instanceof UncheckedIOException
                  ? "unreachable"
                  : "store";
      var error = Remedied.whole(e);
      try {
        if (health.find(target).isEmpty()) health.begin(target, attemptedAt);
        if (health.failed(target, syncClock.instant(), kind, error) == 1) {
          publishSyncTransition(target, false, kind, error.plain());
        }
      } catch (RuntimeException recordingFailure) {
        e.addSuppressed(recordingFailure);
        unrecorded(recordingFailure);
      }
      throw e;
    }
    if (health.succeeded(
        target,
        syncClock.instant(),
        round.report(),
        round.fetchedBytes(),
        round.sentBytes(),
        round.freedBytes(),
        round.denials())) {
      publishSyncTransition(target, true, null, null);
    }
    return round;
  }

  /**
   * Says, once for each cause, that a round's failure could not be recorded: its sync health then
   * still reads as syncing, so nothing that reads it would show the failure.
   */
  private void unrecorded(RuntimeException recordingFailure) {
    var cause = Objects.toString(recordingFailure.getMessage(), recordingFailure.toString());
    if (!cause.equals(lastUnrecorded)) {
      lastUnrecorded = cause;
      System.err.println(
          "  sync: this round's failure could not be recorded, so sync status does not show it: "
              + cause);
    }
  }

  SailOperations useSyncClock(Clock clock) {
    this.syncClock = Objects.requireNonNull(clock, "clock");
    return this;
  }

  private void publishSyncTransition(String peer, boolean recovered, String kind, String error) {
    var config = syncOperations.configuration();
    var host = Objects.toString(config.handle(), HostInfo.hostname());
    var event = SyncTransitionEvents.health(peer, recovered, kind, error, host);
    if (eventBus != null) {
      publishOnBus(event);
    } else {
      new EventStore(controlPlane)
          .insert(
              new EventStore.EventRow(
                  0,
                  event.ts(),
                  event.type(),
                  event.project(),
                  null,
                  event.agent(),
                  event.host(),
                  YamlUtil.dumpJson(event.data())));
    }
  }

  @Override
  public SyncStatus syncStatus() {
    var config = syncOperations.configuration();
    var health = new SyncHealth(controlPlane).find(config.main()).orElse(null);
    return health == null
        ? SyncStatus.unattempted(config.role(), config.main())
        : new SyncStatus(
            config.role(),
            config.main(),
            health.lastReport(),
            health.state(),
            health.lastAttemptAt(),
            health.lastSuccessAt(),
            health.consecutiveFailures(),
            health.lastErrorKind(),
            health.lastError(),
            health.staleSince(),
            health.fetchedBytes(),
            health.sentBytes(),
            health.freedBytes(),
            health.denials());
  }

  @Override
  public List<SyncConflicts.Conflict> conflicts() {
    return new ConflictOperations(controlPlane).list();
  }

  @Override
  public SyncConflicts.Conflict conflict(String type, String id) {
    return new ConflictOperations(controlPlane).find(type, id);
  }

  @Override
  public String conflictMergeTemplate(String type, String id) {
    return new ConflictOperations(controlPlane).mergeTemplate(type, id);
  }

  @Override
  public SyncConflicts.Conflict resolveConflict(String type, String id, Resolution resolution) {
    var resolved = new ConflictOperations(controlPlane).resolve(type, id, resolution);
    triggerSyncAfterWrite();
    return resolved;
  }

  /**
   * The change feed over this box's change log, its rows each read as its own list route reads it;
   * a message is steered, so a reader who hears only steering is told nothing of one deleted or
   * erased. A box built without its control plane keeps no change log, and feeds nothing ({@link
   * ChangeFeed#NONE}).
   */
  @Override
  public ChangeFeed changes() {
    if (controlPlane == null) {
      return ChangeFeed.NONE;
    }
    return new JournalFeed(
        new ChangeLog(controlPlane),
        new FeedPositions(controlPlane),
        new FeedFloors(controlPlane),
        Map.of(
            Erasure.SPEC,
            new JournalFeed.Fed(this::readableSpecs, false),
            Erasure.ROOM,
            new JournalFeed.Fed(this::readableRooms, false),
            Erasure.MESSAGE,
            new JournalFeed.Fed(this::readableMessages, true)),
        this::freshenForRead);
  }

  /**
   * The specs among {@code ids} the reader may see, as the feed shapes each ({@link
   * GlobalSpecsListResponse#fed}).
   */
  private Map<String, Mappable> readableSpecs(List<String> ids) {
    var rows = new LinkedHashMap<String, Mappable>();
    globalSpecOps
        .readableViews(ids)
        .forEach((id, view) -> rows.put(id, () -> GlobalSpecsListResponse.fed(view)));
    return rows;
  }

  /**
   * The rooms among {@code ids} the reader may see, as the feed shapes each ({@link
   * RoomsListResponse#fed}).
   */
  private Map<String, Mappable> readableRooms(List<String> ids) {
    var rows = new LinkedHashMap<String, Mappable>();
    for (var view :
        viewsOf(
            ReadFilter.readable(
                Actor.reader(), requireRoomStore().findByIds(ids), RoomStore.RoomRow::project))) {
      rows.put(view.id(), () -> RoomsListResponse.fed(view));
    }
    return rows;
  }

  /**
   * The messages among {@code ids} the reader may see, as a read of their conversation shapes them:
   * the store's read of each, in a conversation the reader may see ({@link #requireRoomOrSpec}).
   */
  private Map<String, SpecMessageView> readableMessages(List<String> ids) {
    var messages = requireMessageStore().findReadable(ids);
    var conversations =
        conversations(messages.stream().map(MessageStore.MessageRow::roomId).toList());
    var views = new LinkedHashMap<String, SpecMessageView>();
    for (var message : messages) {
      ReadFilter.readable(
              Actor.reader(),
              Optional.ofNullable(conversations.get(message.roomId())),
              RoomStore.RoomRow::project)
          .ifPresent(room -> views.put(message.id(), SpecMessageView.from(message)));
    }
    return views;
  }

  @Override
  public ProjectFiles projectFiles(String project) {
    return new SharedProjectFiles(
        new FileStore(controlPlane), projectsDir, readable(project), FileLimits.load());
  }

  private final ShellExec shell;
  private final SessionYield sessionYield;
  private final WatcherSpawner watcherSpawner;
  private final EventBus eventBus;
  private final SpecStore specStore;
  private final ReviewStore reviewStore;
  private final RunStore runStore;
  private final ProjectStore projectStore;
  private final Supplier<ConnectEnvironment> connectEnvironment;
  private SyncScheduler syncScheduler;
  private final ProjectLoader projects;
  private final SnapshotOperations snapshotOps;
  private final GlobalSpecOperations globalSpecOps;
  private final LoginOperations loginOps;
  private SpecPruner pruner;
  private EventDoor door;
  private final ReviewOperations reviewOps;
  private final DispatchOperations dispatchOps;
  private ProjectSkills projectSkills = ProjectSkills.none();
  private final StopOperations stopOps;
  private final FdeStore fdeStore;
  private final AgentProcess chatProcesses;
  private MessageStore messageStore;
  private RoomStore roomStore;
  private BoxCredentialStore boxCredentialStore;
  private EventStore eventStore;

  public SailOperations() {
    this(new ShellExecutor(false), ProjectReader.ofCatalog(null));
  }

  public SailOperations(ShellExec shell, ProjectReader definitions) {
    this(shell, definitions, WatcherSpawner::spawnProcess);
  }

  SailOperations(
      ShellExec shell, ProjectReader definitions, WatcherSpawner.ProcessSpawner watcherFallback) {
    this(shell, definitions, watcherFallback, null);
  }

  /** Construct with explicit event-bus wiring; used by {@link SailApiServer}. */
  public SailOperations(ShellExec shell, ProjectReader definitions, EventBus eventBus) {
    this(shell, definitions, WatcherSpawner::spawnProcess, eventBus, null, null);
  }

  /** Construct with database-backed stores; used by the control plane server. */
  public SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      EventBus eventBus,
      SpecStore specStore,
      ReviewStore reviewStore) {
    this(shell, definitions, WatcherSpawner::spawnProcess, eventBus, specStore, reviewStore);
  }

  /** Construct with database-backed spec store (no review store). */
  public SailOperations(
      ShellExec shell, ProjectReader definitions, EventBus eventBus, SpecStore specStore) {
    this(shell, definitions, eventBus, specStore, null);
  }

  /** Construct with the project catalog included but no sync or run aggregate. */
  public SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      EventBus eventBus,
      SpecStore specStore,
      ReviewStore reviewStore,
      ProjectStore projectStore) {
    this(
        shell,
        definitions,
        eventBus,
        specStore,
        reviewStore,
        null,
        projectStore,
        SyncScheduler.disabled(),
        null,
        SessionYield.NONE);
  }

  /**
   * As {@link #SailOperations(ShellExec, ProjectReader, EventBus, EventSubscriber, SpecStore,
   * ReviewStore, ProjectStore)} with the node's sync-on-write scheduler, the run aggregate, the FDE
   * roster, and the pty host seam; used by {@code sail server start} so spec mutations propagate to
   * main, stale reads freshen without a manual {@code sail sync}, dispatches record their runs —
   * without the run store every {@code /v1/runs} route refuses and API-lane dispatches silently
   * record no run at all — dispatch trusts only handles present in the synced roster, and a claim
   * ends the resumed conversations it displaces. Every other constructor serves lanes with no pty
   * host.
   */
  public SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      EventBus eventBus,
      SpecStore specStore,
      ReviewStore reviewStore,
      RunStore runStore,
      ProjectStore projectStore,
      SyncScheduler syncScheduler,
      FdeStore fdeStore,
      SessionYield sessionYield) {
    this(
        shell,
        definitions,
        WatcherSpawner::spawnProcess,
        eventBus,
        specStore,
        reviewStore,
        runStore,
        projectStore,
        ConnectEnvironment.detector(),
        syncScheduler,
        fdeStore,
        sessionYield);
  }

  public SailOperations useSyncScheduler(SyncScheduler scheduler) {
    this.syncScheduler = Objects.requireNonNull(scheduler, "scheduler");
    if (controlPlane != null) scheduler.useHealth(this::syncStatus);
    return this;
  }

  /** Wires the message store into the operations and dispatch lanes; returns {@code this}. */
  public SailOperations useMessages(MessageStore messageStore) {
    this.messageStore = Objects.requireNonNull(messageStore, "messageStore");
    this.dispatchOps.useMessages(messageStore);
    return this;
  }

  /** Wires the room store — the authoritative home of membership state; returns {@code this}. */
  public SailOperations useRooms(RoomStore roomStore) {
    this.roomStore = Objects.requireNonNull(roomStore, "roomStore");
    this.dispatchOps.useRooms(roomStore);
    return this;
  }

  /** Wires the box's ambient credential store for the local socket lane; returns {@code this}. */
  public SailOperations useBoxCredentials(BoxCredentialStore boxCredentialStore) {
    this.boxCredentialStore = Objects.requireNonNull(boxCredentialStore, "boxCredentialStore");
    return this;
  }

  /** Wires the audit store so per-spec event history is servable; returns {@code this}. */
  public SailOperations useEvents(EventStore eventStore) {
    this.eventStore = Objects.requireNonNull(eventStore, "eventStore");
    return this;
  }

  /**
   * The box's own person the box credential stands for, resolved when asked: the FDE this node is
   * now, with the role and scope {@link RoleRule} gives them on the in-container lane, whose column
   * narrows a credential anything in the container can read. The credential proves only that it was
   * minted for that FDE, so one minted for an FDE the box no longer is refuses, and so does a
   * disabled FDE or one the roster does not know. On main or a standalone box it stands for no one:
   * every person's workspace there shares the socket's mount, so none may act as the box's person.
   * Empty when the box store is not wired (a lane that never authenticates is a lane that fails
   * closed).
   */
  @Override
  public Optional<Actor> boxActorForCredential(String credential) {
    if (boxCredentialStore == null) {
      return Optional.empty();
    }
    var roles = roles();
    return boxCredentialStore
        .resolve(credential)
        .filter(minted -> roles.nodeFde().filter(minted::equals).isPresent())
        .flatMap(minted -> roles.principal(RoleRule.Credential.container()));
  }

  SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      WatcherSpawner.ProcessSpawner watcherFallback,
      EventBus eventBus) {
    this(shell, definitions, watcherFallback, eventBus, null, null);
  }

  SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      WatcherSpawner.ProcessSpawner watcherFallback,
      EventBus eventBus,
      SpecStore specStore,
      ReviewStore reviewStore) {
    this(shell, definitions, watcherFallback, eventBus, specStore, reviewStore, null);
  }

  SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      WatcherSpawner.ProcessSpawner watcherFallback,
      EventBus eventBus,
      SpecStore specStore,
      ReviewStore reviewStore,
      RunStore runStore) {
    this(
        shell,
        definitions,
        watcherFallback,
        eventBus,
        specStore,
        reviewStore,
        runStore,
        null,
        ConnectEnvironment.detector(),
        SyncScheduler.disabled(),
        null,
        SessionYield.NONE);
  }

  SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      WatcherSpawner.ProcessSpawner watcherFallback,
      EventBus eventBus,
      SpecStore specStore,
      ReviewStore reviewStore,
      RunStore runStore,
      ProjectStore projectStore,
      Supplier<ConnectEnvironment> connectEnvironment) {
    this(
        shell,
        definitions,
        watcherFallback,
        eventBus,
        specStore,
        reviewStore,
        runStore,
        projectStore,
        connectEnvironment,
        SyncScheduler.disabled(),
        null,
        SessionYield.NONE);
  }

  SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      WatcherSpawner.ProcessSpawner watcherFallback,
      EventBus eventBus,
      SpecStore specStore,
      ReviewStore reviewStore,
      RunStore runStore,
      ProjectStore projectStore,
      Supplier<ConnectEnvironment> connectEnvironment,
      SyncScheduler syncScheduler,
      FdeStore fdeStore,
      SessionYield sessionYield) {
    this(
        shell,
        definitions,
        watcherFallback,
        eventBus,
        specStore,
        reviewStore,
        runStore,
        projectStore,
        connectEnvironment,
        syncScheduler,
        fdeStore,
        sessionYield,
        new OperationHooks(
            event -> {
              if (eventBus != null) eventBus.publish(event);
            },
            new WatcherSpawner(shell, watcherFallback),
            Workspaces.onThisBox(shell),
            DispatchOperations.shellLauncher(shell),
            DispatchOperations.Listener.NONE,
            StopOperations.Listener.NONE,
            new ContainerAgentProcess(shell)));
  }

  public SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      WatcherSpawner.ProcessSpawner watcherFallback,
      EventBus eventBus,
      SpecStore specStore,
      ReviewStore reviewStore,
      RunStore runStore,
      ProjectStore projectStore,
      Supplier<ConnectEnvironment> connectEnvironment,
      SyncScheduler syncScheduler,
      FdeStore fdeStore,
      SessionYield sessionYield,
      OperationHooks hooks) {
    this.shell = shell;
    this.sessionYield = sessionYield;
    this.watcherSpawner = hooks.watcher();
    this.eventBus = eventBus;
    this.specStore = specStore;
    this.reviewStore = reviewStore;
    this.runStore = runStore;
    this.projectStore = projectStore;
    this.connectEnvironment = connectEnvironment;
    this.syncScheduler = syncScheduler;
    this.fdeStore = fdeStore;
    this.chatProcesses = hooks.processes();
    this.projects = new ProjectLoader(shell, definitions);
    this.snapshotOps = new SnapshotOperations(shell, projects, runStore, this::publishOnBus);
    this.globalSpecOps =
        new GlobalSpecOperations(
            specStore,
            reviewStore,
            eventBus,
            runStore,
            () -> roomStore,
            this::authoritative,
            definitions,
            () -> attention);
    this.reviewOps = new ReviewOperations(reviewStore, specStore);
    var workspaces = hooks.workspaces();
    this.loginOps =
        new LoginOperations(
            fdeStore,
            runStore,
            this::publishOnBus,
            handle ->
                workspaces.refresh(
                    WorkspaceOwner.onThisBox(fdeStore, handle, box().handle()),
                    projects::definition));
    this.dispatchOps =
        new DispatchOperations(
            shell,
            definitions,
            specStore,
            reviewStore,
            runStore,
            fdeStore,
            hooks.events(),
            this.watcherSpawner,
            hooks.workspaces(),
            hooks.launcher(),
            hooks.dispatchListener(),
            sessionYield);
    this.dispatchOps.liveMembers().useRoom(this::postAsRun);
    this.dispatchOps.useBox(this::box);
    this.stopOps =
        specStore != null && runStore != null
            ? new StopOperations(
                shell,
                definitions,
                specStore,
                runStore,
                hooks.events(),
                StopOperations.sessionHalter(shell),
                hooks.stopListener())
            : null;
  }

  /**
   * The sweep of this box's spec workspaces ({@link SpecWorkspaces}) over its control plane, for
   * the box whose handle {@code localHandle} answers, telling a spec's room as every lane does.
   */
  public SpecWorkspaces specWorkspaces(Supplier<String> localHandle) {
    requireHost(controlPlane);
    return new SpecWorkspaces(
        Workspaces.onThisBox(shell),
        shell,
        SailPaths.locksDir(),
        specStore,
        runStore,
        new ChangeLog(controlPlane),
        ProjectReader.ofCatalog(projectStore),
        dispatchOps.room(),
        dispatchOps.runReports(),
        identity()::workspaceOwner,
        localHandle,
        DateTimeUtils::now);
  }

  /**
   * The box's side of threads' computers: made and started through each owner's workspace doors on
   * this box, as the person the role rule says they act as.
   */
  public ThreadMachines threadMachines(BooleanSupplier defaultTemplateWarming) {
    requireHost(controlPlane);
    var roles = roles();
    return new ThreadMachines(
        new IncusComputers(
            this::workspaceDoors,
            Workspaces.onThisBox(shell),
            shell,
            SailPaths.locksDir(),
            projectCatalog(),
            ProjectReader.ofCatalog(projectStore),
            SailPaths::projectFilesDir,
            chats()::forgetWorkspace,
            new Presence(sessionYield, new BoxInstances(shell))),
        id ->
            fdeStore
                .byId(id)
                .flatMap(
                    fde ->
                        roles.principal(RoleRule.Credential.person(fde.handle(), Actor.Lane.API))),
        ComputerConfig.load().perPerson(ComputerRules.RUNNING_CAP),
        defaultTemplateWarming);
  }

  /** The live members of this box's rooms — see {@link DispatchOperations#liveMembers}. */
  public LiveMembers liveMembers() {
    return dispatchOps.liveMembers();
  }

  /**
   * A live member's reply, posted as {@code run}'s principal through the door the {@code spec} CLI
   * posts through, under the actor that CLI would be given: the message rule, the announcement and
   * the sync trigger are the same. Returns the id of the message.
   *
   * @throws ApiException when the run's FDE holds no role any more, or the room refuses the post
   */
  private String postAsRun(
      RunStore.RunRow run, String roomId, String text, MessageStore.Mark mark) {
    var actor =
        runActor(run)
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.FORBIDDEN,
                        "Run " + run.id() + " acts for nobody this box knows, so it cannot post."));
    var posted =
        Actor.call(
            actor,
            () ->
                postRoomMessage(roomId, new SpecMessageRequest(text, null, mark), actor.handle()));
    return switch (posted) {
      case Result.Success<SpecMessageResponse> landed -> landed.value().message().id();
      case Result.Failure<SpecMessageResponse> refused -> throw ApiException.of(refused);
    };
  }

  /** Launches a room wake through the shared dispatch executor — see {@code startRoomRun} there. */
  public String startRoomRun(String project, String specId, String localHandle) {
    return dispatchOps.startRoomRun(project, specId, localHandle);
  }

  /**
   * Where a project's skills are read from on this box: the project's files once the control plane
   * is wired, none before. The launcher, provisioning and apply share it.
   */
  public ProjectSkills projectSkills() {
    return projectSkills;
  }

  @Override
  public SkillOperations skills() {
    return new SkillOperations(projectSkills, shell, projects, projectCatalog());
  }

  @Override
  public StackOperations stack() {
    return new StackOperations(shell, projectCatalog(), projects, Thread::sleep, System::nanoTime);
  }

  @Override
  public LoginOperations logins() {
    return loginOps;
  }

  @Override
  public PasskeyOperations passkeys() {
    return new PasskeyOperations(controlPlane);
  }

  @Override
  public PreferenceOperations preferences() {
    return new PreferenceOperations(controlPlane);
  }

  /** The review and fix lanes the review pipeline launches through — see {@code reviewLanes}. */
  public ReviewLanes reviewLanes() {
    return dispatchOps.reviewLanes();
  }

  /** Where this box's finishers read run reports and say them — see {@code runReports}. */
  public RunReports runReports() {
    return dispatchOps.runReports();
  }

  /** Runs the room commit guard through the shared dispatch executor. */
  public void guardRoomRun(String project, String runId) {
    dispatchOps.guardRoomRun(project, runId);
  }

  private void publishOnBus(Event event) {
    if (eventBus != null) {
      eventBus.publish(event);
    }
  }

  @Override
  public Result<HealthResponse> health() {
    return Result.success(new HealthResponse("ok"));
  }

  @Override
  public Result<ProjectListResponse> projects() {
    return safe(this::projectsValue);
  }

  @Override
  public Result<FdesResponse> fdes() {
    if (fdeStore == null) {
      return storeUnavailable("FDE roster").failure().asFailure();
    }
    return safe(this::fdesValue);
  }

  /**
   * The roster as the caller may read it ({@link FdeStore#visibleTo}), each FDE's scope named only
   * to a caller who manages people ({@link Action#MANAGE_PEOPLE}).
   */
  private FdesResponse fdesValue() {
    var reader = Actor.current();
    var grants =
        Access.decide(reader, Action.MANAGE_PEOPLE, Resources.people()) instanceof Decision.Allowed;
    var roster =
        fdeStore.visibleTo(reader.actingFde(), Access.audience(reader)).stream()
            .map(
                fde ->
                    new FdeSummaryView(
                        fde.handle(),
                        fde.displayName(),
                        fde.email(),
                        fde.role(),
                        grants ? fdeStore.scopeOf(fde.handle()) : null))
            .toList();
    return new FdesResponse(roster);
  }

  @Override
  public Result<AgentsResponse> agents() {
    return Result.success(AgentsResponse.known());
  }

  @Override
  public Result<EngageResponse> addRoomMember(
      String specId, EngageRequest request, String localHandle) {
    freshenForRead();
    var result =
        safe(
            () -> {
              var launch =
                  dispatchOps.engage(
                      specId,
                      request.agent(),
                      request.mode(),
                      request.model(),
                      request.snapshot(),
                      localHandle);
              return new EngageResponse(launch.agent(), launch.mode());
            });
    if (result instanceof Result.Success<EngageResponse>) {
      triggerSyncAfterWrite();
    }
    return result;
  }

  @Override
  public Result<SpecMessagesResponse> roomMessages(
      String roomId, String before, String after, int limit) {
    return safeRead(
        () -> {
          if (before != null && after != null) {
            throw new ApiException(
                ErrorCode.BAD_REQUEST, "before and after are exclusive; pass at most one.");
          }
          var room = requireRoomOrSpec(roomId);
          List<SpecMessageView> messages;
          try {
            var store = requireMessageStore();
            var rows =
                after != null
                    ? store.listAfter(room.id(), after, limit)
                    : store.list(room.id(), before, limit);
            messages = rows.stream().map(SpecMessageView::from).toList();
          } catch (IllegalArgumentException invalid) {
            throw ApiException.of(ErrorCode.BAD_REQUEST, invalid);
          }
          return new SpecMessagesResponse(room.id(), messages);
        });
  }

  @Override
  public Result<SpecMessageResponse> postRoomMessage(
      String roomId, SpecMessageRequest request, String authorHandle) {
    return safeWrite(
        () -> {
          var room = requireRoomOrSpec(roomId);
          return appendMessage(room.project(), room.id(), request, authorHandle);
        });
  }

  /**
   * Appends into a room and publishes {@code spec_message_posted} under the project the message is
   * filed in — a reply's is its thread's, wherever the room has moved since — so a stream that
   * cannot read the message is never told of it; {@code project}, the room's, places a message the
   * journal filed nowhere.
   */
  private SpecMessageResponse appendMessage(
      String project, String roomId, SpecMessageRequest request, String author) {
    var store = requireMessageStore();
    MessageStore.MessageRow row;
    try {
      row = store.append(roomId, author, request.body(), request.replyTo(), request.mark());
    } catch (IllegalArgumentException invalid) {
      throw ApiException.of(ErrorCode.BAD_REQUEST, invalid);
    }
    attend(roomId, AttentionStore.Channel.POST);
    var data = new LinkedHashMap<String, Object>();
    data.put(Event.WellKnownData.MESSAGE_ID, row.id());
    data.put("preview", preview(row.body()));
    if (row.question()) {
      data.put("question", true);
    }
    publishOnBus(
        Event.of(
            Objects.requireNonNullElse(store.projectOf(row), project),
            roomId,
            Event.WellKnownTypes.SPEC_MESSAGE_POSTED,
            author,
            HostInfo.hostname(),
            data));
    triggerSyncAfterWrite();
    return new SpecMessageResponse(SpecMessageView.from(row));
  }

  /**
   * The conversation behind {@code roomId} ({@link #roomOrSpec}) an operation addresses, to read or
   * to post in; {@code ROOM_NOT_FOUND} when there is none, or none the caller's scope admits.
   */
  private RoomStore.RoomRow requireRoomOrSpec(String roomId) {
    return ReadFilter.readable(Actor.reader(), roomOrSpec(roomId), RoomStore.RoomRow::project)
        .orElseThrow(() -> Refusals.roomNotFound(roomId));
  }

  /**
   * The conversation behind {@code roomId}, resolved spec-first: a spec answers as its room, its
   * identity room or the room it was born in, even before that room's row has arrived; a genuinely
   * spec-less room answers from its own row.
   */
  private Optional<RoomStore.RoomRow> roomOrSpec(String roomId) {
    return Optional.ofNullable(conversations(List.of(roomId)).get(roomId));
  }

  /**
   * The conversation behind each of {@code ids} that has one, as {@link #roomOrSpec} resolves it,
   * keyed by the id asked: the specs and the rooms are each read once, however many ids.
   */
  private Map<String, RoomStore.RoomRow> conversations(List<String> ids) {
    var specs = new HashMap<String, SpecStore.SpecRow>();
    if (specStore != null) {
      specStore.findByIds(ids).forEach(spec -> specs.put(spec.id(), spec));
    }
    var rooms = new HashMap<String, RoomStore.RoomRow>();
    if (roomStore != null) {
      var wanted = new LinkedHashSet<>(ids);
      specs.values().forEach(spec -> wanted.add(spec.roomIdOrIdentity()));
      roomStore.findByIds(wanted).forEach(room -> rooms.put(room.id(), room));
    }
    var found = new LinkedHashMap<String, RoomStore.RoomRow>();
    for (var id : ids) {
      var spec = specs.get(id);
      var room =
          spec == null ? rooms.get(id) : rooms.getOrDefault(spec.roomIdOrIdentity(), roomOf(spec));
      if (room != null) {
        found.put(id, room);
      }
    }
    return found;
  }

  /** The room a spec converses in before that room's row has arrived: the spec's, as it stands. */
  private static RoomStore.RoomRow roomOf(SpecStore.SpecRow spec) {
    return new RoomStore.RoomRow(
        spec.roomIdOrIdentity(),
        spec.project(),
        spec.title(),
        spec.assignee(),
        null,
        null,
        spec.createdBy(),
        spec.createdAt(),
        spec.updatedAt(),
        spec.updatedBy());
  }

  @Override
  public Result<RoomDetailResponse> createRoom(RoomCreateRequest request, String localHandle) {
    var actor = Actor.current();
    freshenForRead();
    var result =
        safe(
            () -> {
              var store = requireRoomStore();
              if (request.id() == null || request.id().isBlank()) {
                throw new ApiException(ErrorCode.INVALID_REQUEST, "room id is required.");
              }
              if (request.title() == null || request.title().isBlank()) {
                throw new ApiException(ErrorCode.INVALID_REQUEST, "room title is required.");
              }
              if (request.project() == null || request.project().isBlank()) {
                throw new ApiException(ErrorCode.INVALID_REQUEST, "room project is required.");
              }
              NameValidator.requireValidSpecId(request.id());
              requireValidWake(request.wake());
              Function<String, RoomDetailResponse> create =
                  roster ->
                      store.atomically(
                          () -> {
                            requireUnclaimedRoomId(store, request.id());
                            store.create(
                                new RoomStore.RoomRow(
                                    request.id(),
                                    request.project(),
                                    request.title(),
                                    actor.handle(),
                                    request.wake(),
                                    roster,
                                    null,
                                    null,
                                    null,
                                    null));
                            return detailOf(store.findById(request.id()).orElseThrow());
                          });
              if (request.member() == null) {
                return create.apply(null);
              }
              NameValidator.requireValidProjectName(request.project());
              requireUnclaimedRoomId(store, request.id());
              return dispatchOps.createSeated(
                  request.id(),
                  request.project(),
                  actor.handle(),
                  request.member(),
                  localHandle,
                  create);
            });
    if (result instanceof Result.Success<RoomDetailResponse>) {
      triggerSyncAfterWrite();
    }
    return result;
  }

  /**
   * A room id must be free on both sides of the conversation namespace: {@link #requireRoomOrSpec}
   * resolves spec-first, so a room minted under an existing spec's id would be unaddressable —
   * every message to it would land in that spec's home room. Mirrors the reservation a spec birth
   * makes.
   */
  private void requireUnclaimedRoomId(RoomStore store, String id) {
    if (specStore != null && specStore.findById(id).isPresent()) {
      throw new ApiException(
          ErrorCode.CONFLICT,
          "Spec '" + id + "' already owns that conversation id.",
          "Pick a room id that is not a spec id.");
    }
    if (store.findById(id).isPresent()) {
      throw new ApiException(ErrorCode.CONFLICT, "Room '" + id + "' already exists.");
    }
  }

  /** Lists rooms, every project's or one project's, each with its attached specs. */
  @Override
  public Result<RoomsListResponse> rooms(String project) {
    return safeRead(
        () -> {
          var store = requireRoomStore();
          var rows =
              ReadFilter.readable(
                  Actor.reader(),
                  project == null || project.isBlank() ? store.listAll() : store.list(project),
                  RoomStore.RoomRow::project);
          var views = viewsOf(rows);
          if (messageStore == null) {
            return new RoomsListResponse(views, Map.of(), Map.of());
          }
          return new RoomsListResponse(
              views,
              formatted(ofReadableRooms(messageStore.latestByRoom())),
              ofReadableRooms(messageStore.openQuestions()));
        });
  }

  /**
   * {@code byRoom}, a fact per room id, keyed only to the rooms the reader may see: a room is its
   * row's project, and one whose row has not arrived is its spec's.
   */
  private <T> Map<String, T> ofReadableRooms(Map<String, T> byRoom) {
    var rooms = List.copyOf(byRoom.keySet());
    var readable = new LinkedHashMap<String, T>();
    for (var room : ReadFilter.readable(Actor.reader(), rooms, projectsOfRooms(rooms))) {
      readable.put(room, byRoom.get(room));
    }
    return readable;
  }

  /**
   * The project of each of {@code rooms}, as {@link #roomOrSpec} resolves it: every one resolved in
   * one read, the first time one is asked, so a reader no project hides a room from asks none.
   */
  private Function<String, String> projectsOfRooms(List<String> rooms) {
    return new Function<>() {
      private Map<String, RoomStore.RoomRow> resolved;

      @Override
      public String apply(String room) {
        if (resolved == null) {
          resolved = conversations(rooms);
        }
        var conversation = resolved.get(room);
        return conversation == null ? null : conversation.project();
      }
    };
  }

  /** {@code byRoom}'s instants as the edge prints them. */
  private static Map<String, String> formatted(Map<String, Instant> byRoom) {
    var formatted = new LinkedHashMap<String, String>();
    byRoom.forEach((room, at) -> formatted.put(room, DateTimeUtils.format(at)));
    return formatted;
  }

  @Override
  public Result<RoomDetailResponse> room(String roomId) {
    return safeRead(
        () -> {
          var store = requireRoomStore();
          return detailOf(
              ReadFilter.readable(
                      Actor.reader(), store.findById(roomId), RoomStore.RoomRow::project)
                  .orElseThrow(() -> Refusals.roomNotFound(roomId)));
        });
  }

  @Override
  public Result<RoomDeletedResponse> deleteRoom(String roomId) {
    freshenForRead();
    var result =
        safe(
            () -> {
              var store = requireRoomStore();
              return store.atomically(
                  () -> {
                    ReadFilter.readable(
                            Actor.reader(), store.findById(roomId), RoomStore.RoomRow::project)
                        .orElseThrow(() -> Refusals.roomNotFound(roomId));
                    var attached = specsIn(roomId);
                    var seen =
                        ReadFilter.readable(Actor.reader(), attached, SpecStore.SpecRow::project);
                    if (!attached.isEmpty()) {
                      throw new ApiException(
                          ErrorCode.CONFLICT,
                          seen.isEmpty()
                              ? "Room '" + roomId + "' holds work outside your project scope."
                              : "Room '" + roomId + "' holds " + seen.size() + " spec(s).",
                          rehoming(seen));
                    }
                    store.delete(roomId);
                    return new RoomDeletedResponse(roomId);
                  });
            });
    if (result instanceof Result.Success<RoomDeletedResponse>) {
      triggerSyncAfterWrite();
    }
    return result;
  }

  private RoomDetailResponse detailOf(RoomStore.RoomRow row) {
    var view = viewOf(row);
    if (messageStore == null) {
      return new RoomDetailResponse(view, null, null);
    }
    return new RoomDetailResponse(
        view,
        DateTimeUtils.format(messageStore.latestByRoom().get(row.id())),
        messageStore.openQuestions().get(row.id()));
  }

  /** The room as its reader sees it, naming the specs attached to it that the reader may see. */
  private RoomView viewOf(RoomStore.RoomRow row) {
    return viewsOf(List.of(row)).getFirst();
  }

  /** {@code rows} as {@link #viewOf} shapes each, the specs attached to them read once. */
  private List<RoomView> viewsOf(List<RoomStore.RoomRow> rows) {
    var attached =
        specStore == null || rows.isEmpty()
            ? Map.<String, List<SpecStore.SpecRow>>of()
            : specStore.listByRooms(rows.stream().map(RoomStore.RoomRow::id).toList());
    return rows.stream()
        .map(
            row ->
                RoomView.from(
                    row,
                    ReadFilter.readable(
                            Actor.reader(),
                            attached.getOrDefault(row.id(), List.of()),
                            SpecStore.SpecRow::project)
                        .stream()
                        .map(SpecStore.SpecRow::id)
                        .toList()))
        .toList();
  }

  /** What to do about {@code attached}, naming only the specs the reader may see. */
  /** How to empty a room that holds {@code seen}, the specs in it the caller may see. */
  private static String rehoming(List<SpecStore.SpecRow> seen) {
    return seen.isEmpty()
        ? "Ask an admin to re-home its specs: none is in a project this FDE is granted."
        : "Delete or re-home its specs first: "
            + seen.stream().map(SpecStore.SpecRow::id).collect(Collectors.joining(", "));
  }

  private List<SpecStore.SpecRow> specsIn(String roomId) {
    return specStore == null ? List.of() : specStore.listByRoom(roomId);
  }

  private RoomStore requireRoomStore() {
    if (roomStore == null) {
      throw new ApiException(
          ErrorCode.COMMAND_FAILED,
          "This box keeps no room aggregate, so rooms cannot be served.",
          "Wire the room store (useRooms) on this box's operations.");
    }
    return roomStore;
  }

  private static void requireValidWake(String wake) {
    if (wake != null && !Set.of("on", "mention", "off").contains(wake)) {
      throw new ApiException(
          ErrorCode.INVALID_REQUEST, "wake must be one of on, mention, off; got '" + wake + "'.");
    }
  }

  @Override
  public Result<RoomMembersResponse> roomMembers(String roomId) {
    freshenForRead();
    return safe(() -> new RoomMembersResponse(dispatchOps.roomMembers(roomId)));
  }

  @Override
  public Result<DisengageResponse> removeRoomMember(String specId, String localHandle) {
    freshenForRead();
    var result = safe(() -> new DisengageResponse(dispatchOps.disengage(specId, localHandle)));
    if (result instanceof Result.Success<DisengageResponse>) {
      triggerSyncAfterWrite();
    }
    return result;
  }

  @Override
  public Result<ProjectResponse> project(String project) {
    return safe(() -> projectValue(readable(project)));
  }

  @Override
  public Result<ProjectDefinitionResponse> projectDefinition(String project) {
    return safe(() -> definitions().definition(project));
  }

  @Override
  public Result<ProjectDefinitionResponse> createProject(Map<String, Object> document) {
    return safe(() -> definitions().create(document));
  }

  @Override
  public Result<ProjectDefinitionResponse> writeProjectSection(
      String project, String section, Object value, String ifMatch) {
    return safe(() -> definitions().writeSection(project, section, value, ifMatch));
  }

  private ProjectDefinitionOperations definitions() {
    return new ProjectDefinitionOperations(projectCatalog(), new BoxInstances(shell));
  }

  @Override
  public Result<ConnectResponse> connect(String project) {
    return safe(() -> connectValue(readable(project)));
  }

  @Override
  public Result<SpecsResponse> specs(String project) {
    return safeRead(() -> specsValue(readable(project)));
  }

  @Override
  public Result<SpecResponse> spec(String project, String specId) {
    return safeRead(() -> specValue(readable(project), specId));
  }

  @Override
  public Result<DispatchResponse> dispatch(
      String project, DispatchRequest request, String localHandle) {
    freshenForRead();
    var result = safe(() -> dispatchValue(readable(project), request, localHandle));
    if (result instanceof Result.Success<DispatchResponse> success
        && success.value().dispatched()) {
      triggerSyncAfterWrite();
    }
    return result;
  }

  @Override
  public Result<SnapshotListResponse> snapshots(String project) {
    return safe(() -> snapshotOps.list(readable(project)));
  }

  /**
   * Read in scope, as the snapshot list is; a box with no ZFS pool lists its default one. A thread
   * computer's title rides only its owner's list ({@link Workspaces#list(String, Predicate,
   * String)}).
   */
  @Override
  public Result<WorkspaceListResponse> workspaces(String project) {
    return safe(
        () -> {
          var readable = readable(project);
          try {
            return new WorkspaceListResponse(
                readable,
                Workspaces.onThisBox(shell)
                    .list(
                        readable,
                        id ->
                            fdeStore != null
                                && fdeStore.byId(id).filter(FdeStore.Fde::active).isPresent(),
                        callerId())
                    .workspaces());
          } catch (Exception unread) {
            if (unread instanceof InterruptedException) {
              Thread.currentThread().interrupt();
            }
            throw ApiException.of(ErrorCode.CONTAINER_ERROR, unread);
          }
        });
  }

  /** The active person the caller is, by id; none for a caller who is no person on this box. */
  private String callerId() {
    return fdeStore == null
        ? null
        : fdeStore
            .byHandle(Actor.current().handle())
            .filter(FdeStore.Fde::active)
            .map(FdeStore.Fde::id)
            .orElse(null);
  }

  @Override
  public Result<TemplateResponse> template(String project) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    new TemplateResponse(
                        templateBuildService().status(projects.definition(readable(project))))));
  }

  @Override
  public Result<TemplateResponse> buildTemplate(String project) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () -> {
                  NameValidator.requireValidProjectName(project);
                  var box = box();
                  WorkspaceDoors.requireBuild(
                      projectCatalog(), project, box.isNode() ? box.handle() : null);
                  var definition = projects.definition(project);
                  var joined = templateBuildService().joining(definition);
                  if (joined.isPresent()) {
                    return new TemplateResponse(joined.get());
                  }
                  var config = TemplateBuild.requireResources(definition);
                  var host = TemplateBuild.hostOf(SailPaths.hostConfigPath());
                  var caller = Actor.current().handle();
                  var tokens =
                      CheckedTokens.of(
                          config,
                          Optional.of(caller),
                          gitTokensOf(caller),
                          asksForCredentials,
                          Map.of());
                  var provision =
                      TemplateBuild.provision(shell, host, config, tokens, projectSkills);
                  return new TemplateResponse(
                      templateBuildService()
                          .start(
                              config,
                              started ->
                                  templateBuild()
                                      .source(
                                          config,
                                          TemplateBuild.poolOf(host),
                                          held -> projectCatalog().findByName(held).isPresent(),
                                          tokens.values(),
                                          SailPaths.templateProvisionState(project),
                                          caller,
                                          templateMoves.steps(project),
                                          provision,
                                          started,
                                          false)));
                }));
  }

  @Override
  public Result<TemplateEditResponse> editTemplate(String project) {
    return templateEditDoor(
        project,
        () -> templateEdit().open(project, Actor.current().handle()),
        (opened, status) -> new TemplateEditResponse(status, opened.alreadyOpen()));
  }

  @Override
  public Result<TemplateResponse> saveTemplate(String project, String note) {
    return templateEditDoor(
        project,
        () ->
            templateEdit()
                .save(
                    project,
                    Actor.current().handle(),
                    note,
                    handle -> TemplateTokens.of(fdeStore, handle)),
        (saved, status) -> new TemplateResponse(status));
  }

  @Override
  public Result<TemplateResponse> discardTemplate(String project) {
    return templateEditDoor(
        project,
        () -> templateEdit().discard(project),
        (restored, status) -> new TemplateResponse(status));
  }

  private <T, R> Result<R> templateEditDoor(
      String project, Callable<T> action, BiFunction<T, TemplateBuildService.Status, R> answer) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () -> {
                  NameValidator.requireValidProjectName(project);
                  var box = box();
                  WorkspaceDoors.requireBuild(
                      projectCatalog(), project, box.isNode() ? box.handle() : null);
                  TemplateEditDoor.requireOwn(controlPlane, project);
                  var done = action.call();
                  templateMoves.moved(project);
                  return answer.apply(
                      done, templateBuildService().status(projects.definition(project)));
                }));
  }

  private TemplateEdit templateEdit() {
    return new TemplateEdit(
        shell.observer(),
        shell,
        SailPaths.locksDir(),
        projectsDir,
        DateTimeUtils::now,
        System::nanoTime);
  }

  /**
   * Asks a repo's host whether it wants credentials through {@code asks}, in place of the network:
   * for a test, which must not reach a real host.
   */
  SailOperations useCredentialProbe(Predicate<String> asks) {
    this.asksForCredentials = Objects.requireNonNull(asks, "asks");
    return this;
  }

  /**
   * Ends the template builds of this box's projects cut short, now and then every {@link
   * TemplateBuildService#CLEANUP_EVERY}: a build sail-api's stop cut, and one whose own process
   * ended (a command-line build killed) while sail-api ran, each template stripped of its builder's
   * credentials and stopped before its record says so. Answers the passes, to close as sail-api
   * stops.
   */
  public AutoCloseable cleanCutTemplateBuilds() {
    return cleanCutTemplateBuilds(TemplateBuildService.CLEANUP_EVERY);
  }

  AutoCloseable cleanCutTemplateBuilds(Duration every) {
    var passes = new PeriodicPass("templates", this::endCutShortTemplateBuilds);
    passes.runIfIdle();
    passes.start(every);
    return passes;
  }

  private void endCutShortTemplateBuilds() {
    templateBuildService()
        .endCutShort(projectCatalog().list().stream().map(ProjectStore.ProjectRow::name).toList());
  }

  private TemplateBuild templateBuild() {
    return new TemplateBuild(SailPaths.locksDir(), projectsDir, DateTimeUtils::now);
  }

  private synchronized TemplateBuildService templateBuildService() {
    if (templateBuildService == null) {
      templateBuildService =
          new TemplateBuildService(
              templateBuild(),
              new WorkspaceTemplate(shell.observer(), shell, SailPaths.locksDir()),
              shell,
              handle -> gitTokensOf(handle).values(),
              failed -> ApiLog.unexpected("a template build", failed),
              templateMoves::moved);
    }
    return templateBuildService;
  }

  /**
   * The box's side of channels' Environments: each template read as this box's builds keep it, a
   * project's containers sized as its definition says, and each template this server's builds and
   * doors move.
   */
  public EnvironmentBox environmentBox() {
    return new EnvironmentBox(
        this::templateStatuses,
        definition ->
            ProjectResourceReconciler.onThisBox(shell.observer(), shell).reconcile(definition),
        templateMoves,
        new BoxTemplates(
            this,
            this::templateEdit,
            this::templateBuild,
            new BoxTemplates.Reads(
                handle -> TemplateTokens.of(fdeStore, handle),
                new Presence(sessionYield, new BoxInstances(shell.observer())),
                handle -> roles().principal(RoleRule.Credential.person(handle, Actor.Lane.API)))));
  }

  /**
   * Each of {@code definitions}' templates now, by project: the first that Incus cannot say ends
   * the read, so a box with no container engine is asked once a pass.
   */
  private Map<String, TemplateBuildService.Status> templateStatuses(
      List<ProjectDefinition> definitions) throws Exception {
    var statuses = new LinkedHashMap<String, TemplateBuildService.Status>();
    for (var definition : definitions) {
      statuses.put(definition.name(), templateBuildService().status(definition));
    }
    return statuses;
  }

  /** The git tokens person {@code handle} stored on this box; none for one it does not know. */
  private Map<String, String> gitTokensOf(String handle) {
    return fdeStore
        .byHandle(handle)
        .map(fde -> fdeStore.logins().gitTokens(fde.id()))
        .orElse(Map.of());
  }

  @Override
  public Result<WorkspaceCreateResponse> createWorkspace(String project, String name) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () -> {
                  var config = projects.definition(readable(project));
                  var created =
                      workspaceDoors()
                          .create(
                              config,
                              name,
                              SailPaths.projectFilesDir(project),
                              held -> projectCatalog().findByName(held).isPresent(),
                              List.of());
                  return new WorkspaceCreateResponse(
                      created,
                      Actor.current().handle(),
                      !ProjectProvisioner.inputs(config, Optional.empty())
                          .equals(created.template().inputs()));
                }));
  }

  @Override
  public Result<WorkspaceChangeResponse> startWorkspace(String project, String name) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    new WorkspaceChangeResponse(
                        workspaceDoors().start(projects.definition(readable(project)), name))));
  }

  @Override
  public Result<AgentOffersResponse> workspaceAgents(
      String project, String name, boolean terminal, boolean signIns) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    workspaceDoors()
                        .agents(
                            projects.definition(readable(project)),
                            name,
                            fdeStore,
                            terminal,
                            signIns)));
  }

  @Override
  public Result<WorkspaceChangeResponse> stopWorkspace(String project, String name) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    new WorkspaceChangeResponse(
                        workspaceDoors().stop(readable(project), name, liveIn(project)))));
  }

  @Override
  public Result<WorkspaceChangeResponse> deleteWorkspace(
      String project, String name, boolean force) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    new WorkspaceChangeResponse(
                        workspaceDoors()
                            .delete(
                                projects.definition(readable(project)),
                                name,
                                liveIn(project),
                                force,
                                Remedy.of(
                                    Remedy.sail(
                                        "project workspace delete", project, name, "--force")),
                                instance -> {}))));
  }

  private WorkspaceDoors workspaceDoors() {
    var box = box();
    return new WorkspaceDoors(
        Workspaces.onThisBox(shell),
        shell,
        identity()::workspaceOwner,
        sessionYield,
        chats()::forgetWorkspace,
        box.isNode() ? box.handle() : null,
        controlPlane == null
            ? WorkspaceDoors.Members.NONE
            : WorkspaceDoors.Members.of(new ChannelComputers(controlPlane)));
  }

  /** Whether a run of spec {@code spec} of {@code project} is live on this box. */
  private Predicate<String> liveIn(String project) {
    return spec -> runStore.liveSpecs(box().handle()).contains(project + "/" + spec);
  }

  @Override
  public Result<SnapshotActionResponse> restoreSnapshot(
      String project, String label, String localHandle) {
    return safe(() -> snapshotOps.restore(taking(Action.RESTORE, project), label, localHandle));
  }

  @Override
  public Result<SnapshotActionResponse> deleteSnapshot(String project, String label) {
    return safe(() -> snapshotOps.delete(taking(Action.RESTORE, project), label));
  }

  @Override
  public Result<AgentStatusResponse> agentStatus(String project, String localHandle) {
    return safe(() -> agentStatusValue(readable(project), localHandle));
  }

  @Override
  public Result<AgentReportResponse> agentReport(String project, String localHandle) {
    return safe(() -> agentReportValue(readable(project), localHandle));
  }

  /** What starts the server that keeps the stores and logs this box answers from. */
  static final Remedy START_SERVER =
      Remedy.of("Start the server with '", Remedy.sail("server start"), "'.");

  /** The refusal for a store this process opened none of. */
  static ApiException storeUnavailable(String store) {
    return new ApiException(ErrorCode.INTERNAL, store + " not available.", START_SERVER);
  }

  /**
   * {@code project} as a route addresses it to read ({@link ProjectGate#readable}): one this box's
   * catalog does not hold is refused, never answered as empty, and one its reader may not read is
   * answered the same, so a caller cannot tell a project it was not granted from one that does not
   * exist.
   */
  private String readable(String project) {
    NameValidator.requireValidProjectName(project);
    ProjectGate.readable(projectCatalog(), project);
    return project;
  }

  /**
   * {@code project} as a route addresses it to take {@code action} on ({@link ProjectGate#taking}).
   */
  private String taking(Action action, String project) {
    NameValidator.requireValidProjectName(project);
    ProjectGate.taking(projectCatalog(), action, project);
    return project;
  }

  /** This box's project catalog, which every project door reads. */
  private ProjectStore projectCatalog() {
    if (projectStore == null) {
      throw storeUnavailable("project catalog");
    }
    return projectStore;
  }

  /**
   * A run acting for no FDE acts for this box's, so a run credential never outranks the FDE whose
   * box launched it; and it sees the projects that FDE does, so a run a scoped FDE started on main
   * reads no more than its owner may, and an ownerless run no more than the box's person. It works
   * what it was launched for, as the role rule derives it from the run and this box's specs.
   */
  @Override
  public Optional<Actor> runActor(RunStore.RunRow run) {
    return roles().principal(RoleRule.Credential.run(run));
  }

  @Override
  public Optional<RunStore.RunRow> runForCredential(String credential) {
    return runStore == null ? Optional.empty() : runStore.findByCredential(credential);
  }

  @Override
  public Result<RunListResponse> runs(String project, String spec) {
    return safe(
        () -> {
          syncScheduler.freshenRead();
          var rows =
              ReadFilter.readable(
                  Actor.reader(), requireRunStore().list(project, spec), RunStore.RunRow::project);
          return new RunListResponse(project, spec, rows.stream().map(RunView::from).toList());
        });
  }

  @Override
  public Result<RunDetailResponse> run(String runId) {
    return safe(
        () -> {
          syncScheduler.freshenRead();
          var run =
              ReadFilter.readable(
                      Actor.reader(), requireRunStore().findById(runId), RunStore.RunRow::project)
                  .orElseThrow(() -> Refusals.runNotFound(runId));
          return new RunDetailResponse(RunView.from(run));
        });
  }

  @Override
  public Result<RunLogResponse> runLog(String runId, int tail, String localHandle) {
    return onLocalRun(runId, localHandle, run -> safe(() -> runLogValue(run, tail)));
  }

  /**
   * Delegates to {@link StopOperations} — the single clean-stop lane shared with {@code sail agent
   * stop} — and renders its outcome. Any mutation (a halted agent, a cancelled spec, a released
   * run) schedules sync-on-write so the terminal state reaches every peer promptly.
   */
  @Override
  public Result<StopRunResponse> stopRun(String runId, String localHandle) {
    if (stopOps == null) {
      return storeUnavailable("Run store").failure().asFailure();
    }
    var outcome =
        safe(() -> stopOps.stop(new StopOperations.RunTarget(runId, null), localHandle, false));
    if (outcome instanceof Result.Failure<StopOperations.Outcome>) {
      return outcome.asFailure();
    }
    var value = outcome.orThrow();
    if (value.mutated()) {
      triggerSyncAfterWrite();
    }
    return Result.success(stopResponse(value));
  }

  private static StopRunResponse stopResponse(StopOperations.Outcome outcome) {
    return switch (outcome) {
      case StopOperations.Stopped stopped ->
          new StopRunResponse(stopped.runId(), true, null, stopped.pid(), stopped.specCancelled());
      case StopOperations.NotRunning notRunning ->
          new StopRunResponse(
              notRunning.runId(), false, notRunning.reason(), null, notRunning.specCancelled());
      case StopOperations.AlreadyTerminal terminal ->
          new StopRunResponse(terminal.runId(), false, terminal.reason(), null, false);
    };
  }

  /**
   * Resolves a run and hands it to {@code served}, the log tail, when the caller may read its log
   * ({@link LogAdmission#of}); an absent store is an internal error.
   */
  private <T> Result<T> onLocalRun(
      String runId, String localHandle, Function<RunStore.RunRow, Result<T>> served) {
    if (runStore == null) {
      return storeUnavailable("Run store").failure().asFailure();
    }
    return switch (LogAdmission.of(
        Actor.current(), runStore.findById(runId), runId, localHandle, this::spec)) {
      case Result.Success<RunStore.RunRow> readable -> served.apply(readable.value());
      case Result.Failure<RunStore.RunRow> refused -> refused.asFailure();
    };
  }

  /** Spec {@code specId} as this box holds it; empty when absent or the store is not wired. */
  private Optional<SpecStore.SpecRow> spec(String specId) {
    return specStore == null ? Optional.empty() : specStore.findById(specId);
  }

  private RunStore requireRunStore() {
    if (runStore == null) {
      throw storeUnavailable("Run store");
    }
    return runStore;
  }

  private ProjectResponse projectValue(String project) {
    var loaded = projects.load(project);
    var declared = loaded.config().agent();
    var agent = declared == null ? null : AgentConfigView.from(loaded.config());
    var member = declared == null ? null : declared.projectMember();
    var reader = Actor.reader();
    var handle = reader.actingFde();
    var homeRoom =
        member == null || Strings.isBlank(handle) || !HomeRoom.has(reader, project, handle)
            ? null
            : HomeRoom.idOf(project, handle);
    return new ProjectResponse(project, statusName(loaded.state()), agent, member, homeRoom);
  }

  /**
   * The full project roster, mirroring {@code sail project list}: every catalogued project plus any
   * plain container without a catalog entry, never a workspace or a template.
   * Catalogued-but-unprovisioned projects surface as {@code not_created}; a live container's state
   * wins over the catalog placeholder.
   */
  private ProjectListResponse projectsValue() {
    var statuses = new TreeMap<String, String>();
    if (projectStore != null) {
      for (var row : projectStore.list()) {
        statuses.put(row.name(), statusName(new ContainerState.NotCreated()));
      }
    }
    for (var container : listContainers()) {
      statuses.put(container.name(), statusName(container.state()));
    }
    var readable =
        ReadFilter.readable(Actor.reader(), List.copyOf(statuses.keySet()), name -> name);
    var templates = templateStates(readable);
    return new ProjectListResponse(
        readable.stream()
            .map(name -> new ProjectListItemView(name, statuses.get(name), templates.get(name)))
            .toList());
  }

  /**
   * The state of each of {@code names}' templates, none on a box that keeps no records of its
   * projects; a box whose Incus cannot say is answered as the failure it is.
   */
  private Map<String, TemplateBuildService.State> templateStates(List<String> names) {
    if (projectsDir == null || names.isEmpty()) {
      return Map.of();
    }
    try {
      return templateBuildService().states(names);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new ApiException(ErrorCode.INTERNAL, "Interrupted.", e);
    } catch (Exception e) {
      throw new ApiException(ErrorCode.COMMAND_FAILED, "Failed to read project templates.", e);
    }
  }

  private List<ContainerManager.ContainerInfo> listContainers() {
    try {
      return new BoxInstances(shell).plain().stream().map(BoxInstances.Instance::info).toList();
    } catch (Exception e) {
      throw new ApiException(ErrorCode.COMMAND_FAILED, "Failed to list project containers.", e);
    }
  }

  private ConnectResponse connectValue(String project) {
    var loaded = projects.loadRunning(project);
    var containerIp = ((ContainerState.Running) loaded.state()).ipv4();
    if (containerIp == null) {
      throw new ApiException(
          ErrorCode.CONTAINER_IP_UNAVAILABLE,
          "Project '" + project + "' is running but has no IP address yet.",
          "Wait a moment and retry.");
    }
    ConnectEnvironment environment;
    try {
      environment = connectEnvironment.get();
    } catch (IllegalStateException damagedKey) {
      throw ApiException.of(ErrorCode.PRECONDITION_FAILED, damagedKey);
    }
    if (Strings.isBlank(environment.serverIp())) {
      throw new ApiException(
          ErrorCode.SERVER_IP_NOT_CONFIGURED,
          "Server IP is not configured on this node.",
          Remedy.of("Run: ", Remedy.sail("host config set server-ip", "<your-server-ip>")));
    }
    return new ConnectResponse(
        project,
        environment.serverIp(),
        environment.serverUser(),
        containerIp,
        ProjectDefinition.USER,
        environment.workstationKeySet());
  }

  private SpecsResponse specsValue(String project) {
    projects.requireExists(project);
    var specs = specStore.projectSpecs(project);
    var summary = SpecCatalog.summarize(specs);
    return new SpecsResponse(
        project,
        specs.stream().map(spec -> SpecView.from(specs, spec)).toList(),
        SpecSummaryView.from(summary.counts()),
        BoardSummaryView.from(summary));
  }

  private SpecResponse specValue(String project, String specId) {
    projects.requireExists(project);
    var specs = specStore.projectSpecs(project);
    var spec = SpecCatalog.findById(specs, specId);
    if (spec == null) {
      throw Refusals.specNotFound(specId);
    }
    var content =
        specStore
            .getContent(specId)
            .map(SpecStore.SpecContent::body)
            .filter(body -> !body.isBlank())
            .orElse(null);
    return new SpecResponse(project, SpecView.from(specs, spec), null, content != null, content);
  }

  private DispatchResponse dispatchValue(
      String project, DispatchRequest request, String localHandle) {
    var outcome =
        dispatchOps.dispatch(
            project,
            new DispatchOperations.Request(
                request.specId(),
                request.mode(),
                request.dryRun(),
                request.repos(),
                request.restart()),
            localHandle);
    return switch (outcome) {
      case DispatchOperations.NoSpecs ignored ->
          new DispatchResponse(project, false, "no_pending_specs", null, null, "", false, false);
      case DispatchOperations.Dispatched dispatched ->
          new DispatchResponse(
              project,
              true,
              null,
              DispatchedSpecView.from(dispatched.taskSpec(), dispatched.branch()),
              AgentStatusView.from(dispatched.agentType(), request.mode(), dispatched.session()),
              dispatched.workspace() == null ? null : dispatched.workspace().instance(),
              dispatched.branchCreated(),
              dispatched.restarted());
    };
  }

  /**
   * The agent status of a project that may host several concurrent runs: every local {@code
   * running} session run — dispatched or ad-hoc — is probed on its own recorded identity and
   * listed, with the newest one filling the single-session fields so the common one-run case reads
   * exactly as before. No run rows means no session: every agent session is a run.
   */
  private AgentStatusResponse agentStatusValue(String project, String localHandle) {
    projects.requireExists(project);
    var agentSession = new AgentSession(shell);
    var running =
        runStore == null
            ? List.<RunStore.RunRow>of()
            : runStore.listForProject(project).stream()
                .filter(DispatchOperations::ownsLiveAgent)
                .filter(run -> run.ownedBy(localHandle))
                .toList();
    if (running.isEmpty()) {
      return AgentStatusResponse.from(project, null, List.of());
    }
    var runs =
        running.stream()
            .map(
                run ->
                    AgentRunView.from(
                        run, querySession(agentSession, run.place(), StopOperations.runUnit(run))))
            .toList();
    var newest =
        querySession(
            agentSession, running.getFirst().place(), StopOperations.runUnit(running.getFirst()));
    return AgentStatusResponse.from(project, newest, runs);
  }

  /**
   * Tails a local run's own log file — the run-scoped {@code ~/.sail/runs/<runId>/agent.log} — so a
   * log address names exactly one execution, never whatever the shared per-container file currently
   * holds. The path is derived from the run's canonical UUID rather than the persisted {@code
   * log_path}: run rows replicate over sync, so a stored path is untrusted input that could point
   * anywhere the container's dev user can read. The provenance guard already established the run is
   * local.
   */
  private RunLogResponse runLogValue(RunStore.RunRow run, int tail) {
    projects.requireExists(run.project());
    if (Strings.isBlank(run.logPath())) {
      return new RunLogResponse(run.id(), List.of(), "This run has no log file.");
    }
    var logPath = AgentUnit.forRun(run.id()).logPath();
    var cmd =
        ContainerExec.asDevUser(
            run.place().instance(), List.of("tail", "-n", String.valueOf(tail), "--", logPath));
    var result = exec(cmd);
    if (!result.ok()) {
      if (result.stderr().contains("No such file")) {
        return new RunLogResponse(run.id(), List.of(), "No log found for this run.");
      }
      throw new ApiException(ErrorCode.AGENT_LOG_FAILED, "Failed to read run log.");
    }
    var lines = Arrays.stream(result.stdout().split("\n")).filter(line -> !line.isEmpty()).toList();
    return new RunLogResponse(run.id(), lines, null);
  }

  private AgentReportResponse agentReportValue(String project, String localHandle) {
    var loaded = projects.load(project);
    try {
      var specs = specStore != null ? specStore.projectSpecs(project) : List.<Spec>of();
      var session =
          runStore != null
              ? runStore.latestForProjectOnNode(project, localHandle).orElse(null)
              : null;
      return AgentReportResponse.from(
          new AgentReporter(shell).generate(project, loaded.config(), specs, session));
    } catch (Exception e) {
      throw new ApiException(ErrorCode.AGENT_REPORT_FAILED, "Failed to generate agent report.", e);
    }
  }

  private static String statusName(ContainerState state) {
    return switch (state) {
      case ContainerState.Running ignored -> "running";
      case ContainerState.Stopped ignored -> "stopped";
      case ContainerState.Frozen ignored -> "frozen";
      case ContainerState.NotCreated ignored -> "not_created";
      case ContainerState.Error ignored -> "error";
    };
  }

  /** Relaunches a run's watcher — see {@link DispatchOperations#relaunchWatcher}. */
  public Optional<WatcherSpawner.Unit> relaunchWatcher(RunStore.RunRow run) throws IOException {
    return dispatchOps.relaunchWatcher(run);
  }

  private AgentSession.SessionInfo querySession(
      AgentSession session, RunPlace place, AgentUnit unit) {
    try {
      return session.queryStatus(place.instance(), unit);
    } catch (Exception e) {
      throw new ApiException(ErrorCode.AGENT_STATUS_FAILED, "Failed to query agent status.", e);
    }
  }

  private ShellExec.Result exec(List<String> command) {
    try {
      return shell.exec(command);
    } catch (Exception e) {
      throw new ApiException(ErrorCode.COMMAND_FAILED, "A sail system command failed.", e);
    }
  }

  /**
   * Event types whose arrival implies a spec mutation on this box that main has not seen: a CLI
   * dispatch's claim, a status flip, and an agent stop (which the lifecycle/review reactors turn
   * into a status transition moments later — well inside the sync debounce window). Publishing one
   * on a node schedules the same debounced propagation as a direct API mutation, so the CLI lane
   * needs no sync wrapper of its own.
   */
  private static final Set<String> SYNC_TRIGGER_EVENTS =
      Set.of(
          Event.WellKnownTypes.SPEC_DISPATCHED,
          Event.WellKnownTypes.SPEC_RESTARTED,
          Event.WellKnownTypes.SPEC_STATUS_CHANGED,
          Event.WellKnownTypes.AGENT_SESSION_STOPPED);

  /**
   * Publishes a client's event through the one {@link EventDoor}: the bound actor must be allowed
   * to drive what the event names, and the bus takes it as the server stamped it.
   */
  @Override
  public Result<EventPublishResponse> publishEvent(Event event) {
    if (eventBus == null) {
      return Result.failure(
          ErrorCode.INTERNAL,
          "Event bus is not wired into this SailOperations instance.",
          "Use the SailOperations constructor that accepts an EventBus.");
    }
    if (door == null) {
      return Result.failure(
          ErrorCode.INTERNAL,
          "This SailOperations instance has no control-plane database to decide an event by.",
          "Open it through OperationsFactory.");
    }
    var result =
        safe(
            () -> {
              var stamped = eventBus.publish(door.admit(event));
              return new EventPublishResponse(stamped.id(), stamped.toMap());
            });
    if (result instanceof Result.Success<EventPublishResponse>
        && SYNC_TRIGGER_EVENTS.contains(event.type())) {
      triggerSyncAfterWrite();
    }
    return result;
  }

  @Override
  public Result<SpecEventsResponse> specEvents(String specId, Long since, int limit) {
    if (Strings.isBlank(specId)) {
      return Result.failure(ErrorCode.INVALID_REQUEST, "spec is required");
    }
    if (since != null && since < 0) {
      return Result.failure(ErrorCode.INVALID_REQUEST, "since must be non-negative, got " + since);
    }
    if (limit <= 0 || limit > 5000) {
      return Result.failure(
          ErrorCode.INVALID_REQUEST, "limit must be between 1 and 5000, got " + limit);
    }
    if (eventStore == null) {
      return Result.success(new SpecEventsResponse(specId, since, limit, 0, List.of()));
    }
    return safe(
        () -> {
          var rows =
              eventStore.forSpec(
                  specId,
                  since,
                  limit,
                  Event.WellKnownTypes.TELEMETRY_TYPES,
                  Access.audience(Actor.reader()));
          var maps = rows.stream().map(SailOperations::eventRowMap).toList();
          return new SpecEventsResponse(specId, since, limit, maps.size(), maps);
        });
  }

  /**
   * The wire view of a stored event row, matching the shape live SSE frames and {@code /recent}
   * carry so one client-side decoder serves all three. A row whose data payload or publisher no
   * longer parses is served without it — one damaged row must not take the whole history read down.
   */
  private static Map<String, Object> eventRowMap(EventStore.EventRow row) {
    var map = new LinkedHashMap<String, Object>();
    map.put("v", Event.CURRENT_VERSION);
    map.put("id", row.id());
    map.put("ts", DateTimeUtils.format(row.timestamp()));
    map.put("project", row.project());
    if (Strings.isNotBlank(row.specId())) {
      map.put("spec", row.specId());
    }
    map.put("type", row.type());
    map.put("agent", row.agent());
    map.put("host", row.host());
    putParsed(map, "data", row.data(), row.id());
    putParsed(map, "publisher", row.publisher(), row.id());
    return map;
  }

  private static void putParsed(Map<String, Object> map, String key, String json, long eventId) {
    if (Strings.isBlank(json)) {
      return;
    }
    try {
      var parsed = YamlUtil.parseMap(json);
      if (!parsed.isEmpty()) {
        map.put(key, parsed);
      }
    } catch (RuntimeException e) {
      ApiLog.unexpected("parsing stored event " + key + " for event " + eventId, e);
    }
  }

  @Override
  public Result<EventBusStatsResponse> eventBusStats() {
    if (eventBus == null) {
      return Result.success(new EventBusStatsResponse(0L, 0L, List.of()));
    }
    return safe(
        () -> {
          var stats = eventBus.stats();
          var subs =
              stats.subscribers().stream()
                  .map(s -> new SubscriberStatsView(s.name(), s.capacity(), s.depth(), s.dropped()))
                  .toList();
          return new EventBusStatsResponse(stats.published(), stats.rejectedSubscribers(), subs);
        });
  }

  /**
   * Maps an operation's outcome onto the wire contract the routers already speak: an {@link
   * ApiException} is a structured refusal, a {@link WriteRefused} is the journal's, answered with
   * its kind's code, an {@link IllegalArgumentException} is a caller error — a validation
   * precondition like "the definition has no such repo" — surfaced as {@code invalid_request} (400)
   * with its message, the same convention {@code ApiRouter} and {@code LocalApiRouter} apply to
   * exceptions escaping their own routing. Only a truly unexpected exception becomes a generic
   * {@code internal} 500, and its stack trace goes to the journal first.
   */
  private static <T> Result<T> safe(Supplier<T> supplier) {
    try {
      return Result.success(supplier.get());
    } catch (ApiException e) {
      return e.failure().asFailure();
    } catch (WriteRefused e) {
      return Refusals.failure(e.refusal());
    } catch (IllegalArgumentException e) {
      return ApiException.of(ErrorCode.INVALID_REQUEST, e).failure().asFailure();
    } catch (Exception e) {
      if (e instanceof Remedied) {
        return ApiException.of(ErrorCode.INTERNAL, e).failure().asFailure();
      }
      ApiLog.unexpected("an API operation", e);
      return Result.failure(ErrorCode.INTERNAL, "sail API operation failed.", e);
    }
  }

  /** Serves a spec read after the TTL-gated freshen, unless the request opted out of sync. */
  private <T> Result<T> safeRead(Supplier<T> supplier) {
    freshenForRead();
    return safe(supplier);
  }

  /** Runs a spec mutation and, when it succeeds, schedules the debounced propagation to main. */
  private <T> Result<T> safeWrite(Supplier<T> supplier) {
    var result = safe(supplier);
    if (result instanceof Result.Success<T>) {
      triggerSyncAfterWrite();
    }
    return result;
  }

  private void freshenForRead() {
    if (!SyncControl.noSync()) {
      syncScheduler.freshenRead();
    }
  }

  private void triggerSyncAfterWrite() {
    if (!SyncControl.noSync()) {
      syncScheduler.afterWrite();
    }
  }

  @Override
  public Result<GlobalSpecsListResponse> globalSpecs(SpecStore.SpecFilter filter) {
    return safeRead(
        () -> {
          var listed = globalSpecOps.list(filter);
          if (messageStore == null) {
            return listed;
          }
          return new GlobalSpecsListResponse(
              listed.specs(),
              listed.total(),
              formatted(ofReadableRooms(messageStore.latestByRoom())),
              ofReadableRooms(messageStore.openQuestions()));
        });
  }

  @Override
  public Result<GlobalSpecDetailResponse> globalSpec(String specId) {
    return detail(() -> globalSpecOps.get(specId));
  }

  @Override
  public Result<GlobalSpecDetailResponse> measuredSpec(String specId) {
    return detail(() -> globalSpecOps.measured(specId, box().boxId()));
  }

  /** The detail {@code read} answers, with the open question of its room the reader may see. */
  private Result<GlobalSpecDetailResponse> detail(Supplier<GlobalSpecDetailResponse> read) {
    return safeRead(
        () -> {
          var detail = read.get();
          if (messageStore == null) {
            return detail;
          }
          return new GlobalSpecDetailResponse(
              detail.spec(),
              detail.body(),
              detail.plan(),
              detail.openFindings(),
              detail.latestRun(),
              detail.measures(),
              ofReadableRooms(messageStore.openQuestions()).get(detail.spec().roomId()));
        });
  }

  @Override
  public Result<GlobalSpecCreatedResponse> createGlobalSpec(SpecCreateRequest request) {
    return safeWrite(() -> globalSpecOps.create(request));
  }

  @Override
  public Result<FollowupSpecResponse> createFollowupSpec(
      String specId, FollowupCreateRequest request) {
    return safeWrite(() -> attended(specId, reviewOps.createFollowup(specId, request)));
  }

  @Override
  public Result<GlobalSpecUpdatedResponse> updateGlobalSpec(
      String specId, SpecUpdateRequest request) {
    return safeWrite(() -> globalSpecOps.update(specId, request));
  }

  @Override
  public Result<GlobalSpecDeletedResponse> deleteGlobalSpec(String specId) {
    return safeWrite(() -> globalSpecOps.delete(specId));
  }

  @Override
  public Result<GlobalSpecContentResponse> globalSpecContent(String specId) {
    return safeRead(() -> globalSpecOps.content(specId));
  }

  @Override
  public Result<GlobalSpecContentResponse> setGlobalSpecContent(
      String specId, SpecContentRequest request) {
    return safeWrite(() -> globalSpecOps.setContent(specId, request));
  }

  @Override
  public Result<RunInboxResponse> runInbox(String runId) {
    return safeRead(
        () -> {
          var run = requireRun(runId);
          if (Strings.isBlank(run.specId())) {
            return new RunInboxResponse(runId, null, List.of(), false);
          }
          var store = requireMessageStore();
          var fetched =
              store.listUndelivered(
                  runRoomId(run), runId, Objects.toString(run.principal(), ""), INBOX_LIMIT + 1);
          var hasMore = fetched.size() > INBOX_LIMIT;
          var fresh = fetched.stream().limit(INBOX_LIMIT).map(SpecMessageView::from).toList();
          return new RunInboxResponse(runId, run.specId(), fresh, hasMore);
        });
  }

  /** The room a run's messages live in: its spec's room, or the raw id for a spec-less run. */
  private String runRoomId(RunStore.RunRow run) {
    if (Strings.isBlank(run.specId()) || specStore == null) {
      return run.specId();
    }
    return specStore
        .findById(run.specId())
        .map(SpecStore.SpecRow::roomIdOrIdentity)
        .orElse(run.specId());
  }

  @Override
  public Result<RunAckResponse> ackRunMessages(String runId, List<String> delivered) {
    return safeWrite(
        () -> {
          var run = requireRun(runId);
          if (delivered.isEmpty()) {
            throw new ApiException(
                ErrorCode.BAD_REQUEST, "delivered must name at least one message id.");
          }
          var store = requireMessageStore();
          for (var messageId : delivered) {
            var onSpec =
                !Strings.isBlank(messageId)
                    && ReadFilter.readable(
                            Actor.reader(), store.findById(messageId), store::projectOf)
                        .filter(message -> message.roomId().equals(runRoomId(run)))
                        .isPresent();
            if (!onSpec) {
              throw new ApiException(
                  ErrorCode.BAD_REQUEST,
                  "delivered must name messages on spec '" + run.specId() + "'.");
            }
          }
          runStore.markDelivered(runId, delivered);
          return new RunAckResponse(runId, delivered.size());
        });
  }

  @Override
  public Result<RunSessionResponse> recordRunSession(
      String runId, String sessionId, String source, String transcriptPath) {
    return safeWrite(
        () -> {
          requireRun(runId);
          if (Strings.isBlank(sessionId)) {
            throw new ApiException(
                ErrorCode.BAD_REQUEST,
                "session_id must not be blank; a prior report is never erased.");
          }
          var session = sessionId.strip();
          var sessionSource = Strings.isBlank(source) ? null : source.strip();
          var transcript = Strings.isBlank(transcriptPath) ? null : transcriptPath.strip();
          runStore.recordSession(runId, session, sessionSource, transcript);
          return new RunSessionResponse(runId, session, sessionSource);
        });
  }

  @Override
  public Result<RoomConversationResponse> recordRoomConversation(
      String roomId, String agent, String sessionId, String source, String transcriptPath) {
    var actor = Actor.current();
    return safe(
        () -> {
          if (Strings.isBlank(sessionId)) {
            throw new ApiException(ErrorCode.BAD_REQUEST, "session_id must not be blank.");
          }
          var room = roomOrSpec(roomId).orElseThrow(() -> Refusals.roomNotFound(roomId));
          Refusals.require(
              MessageAuthority.post(
                  actor,
                  Resources.conversation(
                      room.id(), room.project(), requireRoomStore().owners(room.id()))),
              () -> Refusals.roomNotFound(roomId));
          var cli = Strings.isBlank(agent) ? null : agent.strip();
          var data = new LinkedHashMap<String, Object>();
          data.put("room_id", room.id());
          data.put("session_id", sessionId.strip());
          if (cli != null) {
            data.put("agent", cli);
          }
          if (Strings.isNotBlank(source)) {
            data.put("session_source", source.strip());
          }
          if (Strings.isNotBlank(transcriptPath)) {
            data.put("transcript_path", transcriptPath.strip());
          }
          publishOnBus(
              Event.of(
                  room.project(),
                  room.id(),
                  Event.WellKnownTypes.AGENT_CONVERSATION_STARTED,
                  actor.handle(),
                  HostInfo.hostname(),
                  data));
          return new RoomConversationResponse(room.id(), sessionId.strip(), cli);
        });
  }

  /**
   * The run a delivery or a session report addresses; {@code RUN_NOT_FOUND} when there is none, or
   * its project is outside the caller's scope: a run's credential outlives a revoked grant, and the
   * scope it is resolved with each request does not.
   */
  private RunStore.RunRow requireRun(String runId) {
    if (runStore == null) {
      throw storeUnavailable("Run store");
    }
    return ReadFilter.readable(Actor.reader(), runStore.findById(runId), RunStore.RunRow::project)
        .orElseThrow(() -> Refusals.runNotFound(runId));
  }

  private static final int INBOX_LIMIT = 20;

  private MessageStore requireMessageStore() {
    if (messageStore == null) {
      throw storeUnavailable("Message store");
    }
    return messageStore;
  }

  private static String preview(String body) {
    return Strings.clip(body.replaceAll("\\s+", " ").strip(), 160);
  }

  @Override
  public Result<GlobalSpecHistoryResponse> globalSpecHistory(String specId) {
    return safeRead(() -> globalSpecOps.history(specId));
  }

  @Override
  public Result<SpecMeasures> specMeasures(String specId) {
    return safeRead(() -> globalSpecOps.measures(specId, box().boxId()));
  }

  /**
   * The minute is the server's and the person is the caller's, whatever the client sent (M6); the
   * row is this box's alone, so nothing is synced after it.
   */
  @Override
  public Result<AttentionResponse> attend(String conversation) {
    return safe(
        () -> {
          requireRoomOrSpec(conversation);
          if (attention == null) {
            throw storeUnavailable("Attention store");
          }
          var now = DateTimeUtils.now();
          var recorded =
              Access.attendee(Actor.current())
                  .map(
                      person ->
                          attention.record(person, conversation, now, AttentionStore.Channel.FOCUS))
                  .orElse(false);
          return new AttentionResponse(conversation, AttentionStore.minuteOf(now), recorded);
        });
  }

  @Override
  public Result<SpecMeasuresList> listMeasures(
      SpecStore.SpecFilter filter, String doneSince, String doneUntil) {
    return safeRead(
        () ->
            globalSpecOps.listMeasures(
                filter, SpecMeasuresList.Window.parse(doneSince, doneUntil), box().boxId()));
  }

  @Override
  public Result<PruneReport> pruneSpecs(PruneRequest request) {
    return safeWrite(
        () -> {
          if (pruner == null) {
            throw new ApiException(
                ErrorCode.INTERNAL,
                "This box keeps no erasure log, so nothing can be pruned here.",
                START_SERVER);
          }
          return pruner.prune(request);
        });
  }

  @Override
  public Result<GlobalSpecRestoredResponse> restoreGlobalSpec(
      String specId, SpecRestoreRequest request) {
    return safeWrite(() -> globalSpecOps.restore(specId, request));
  }

  @Override
  public Result<GlobalBoardResponse> globalBoard(String project) {
    return safeRead(
        () -> {
          var board = globalSpecOps.board(project);
          if (messageStore == null) {
            return board;
          }
          var open = ofReadableRooms(messageStore.openQuestions()).keySet();
          var count =
              globalSpecOps
                  .readable(new SpecStore.SpecFilter(project, null, null, null, null))
                  .stream()
                  .filter(row -> open.contains(row.id()))
                  .count();
          return new GlobalBoardResponse(board.board(), board.doneOpenFindings(), (int) count);
        });
  }

  @Override
  public Result<ReviewListResponse> reviewsForSpec(String specId) {
    return safeRead(() -> reviewOps.listForSpec(specId));
  }

  @Override
  public Result<ReviewDetailResponse> reviewDetail(String reviewId) {
    return safeRead(() -> reviewOps.detail(reviewId));
  }

  @Override
  public Result<ReviewApproveResponse> approveReview(String reviewId) {
    return safeWrite(() -> attended(specOfReview(reviewId), reviewOps.approve(reviewId)));
  }

  @Override
  public Result<FindingDismissResponse> dismissFinding(String reviewId, String findingId) {
    return safeWrite(
        () -> attended(specOfReview(reviewId), reviewOps.dismissFinding(reviewId, findingId)));
  }

  /** The spec review {@code reviewId} is of; the review is the caller's to act on by now. */
  private String specOfReview(String reviewId) {
    return reviewStore.findReview(reviewId).map(ReviewStore.ReviewRow::specId).orElse(reviewId);
  }

  /**
   * {@code done}, a review act the caller just made in {@code conversation}, once the caller's
   * minute in it is recorded, when the caller is a person ({@link AttentionStore#attend}).
   */
  private <T> T attended(String conversation, T done) {
    attend(conversation, AttentionStore.Channel.REVIEW_ACT);
    return done;
  }

  /** Records the caller's minute in {@code conversation}, on a box that keeps attention. */
  private void attend(String conversation, AttentionStore.Channel channel) {
    if (attention != null) {
      attention.attend(Actor.current(), conversation, channel);
    }
  }
}
