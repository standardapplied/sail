/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.engine.CompanySocketMount;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.traces.ColdTraceStore;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.InstantSource;
import java.util.Comparator;
import java.util.List;

/**
 * Self-contained test harness exposing a live {@link CompanyTestWorld}, running non-shared thread
 * computer, {@link WakeStores}, {@link CompanySocketHub}, {@link MainLoopLifecycle}, and {@link
 * ColdTraceStore} to sibling {@code ai.singlr.sail.helios} tests while keeping test class coupling
 * low.
 */
public final class DualRuntimeWakeExecutorTestHelper implements AutoCloseable {

  private final CompanyTestWorld world;
  private final StreamLog streamLog;
  private final DatabaseCatalog catalog;
  private final WakeStore wakes;
  private final RoutineStore routines;
  private final TurnStore turns;
  private final ChatStore chats;
  private final CompanyStores stores;
  private final ColdTraceStore traces;
  private final CompanySocketHub hub;
  private final MainLoopLifecycle lifecycle;
  private final Path sockRoot;
  private final Path expectedSockDir;
  private final String proactiveThreadId;
  private final String noComputerThreadId;

  private DualRuntimeWakeExecutorTestHelper(Path tempDir) throws IOException {
    this.sockRoot = Files.createTempDirectory(Path.of("/tmp").toRealPath(), "hs");
    this.world = new CompanyTestWorld(tempDir);
    try {
      this.streamLog = new StreamLog(world.db, (event, audience) -> {});
      this.catalog = new DatabaseCatalog(world.db);
      this.wakes = new WakeStore(world.db, world.clock);
      this.routines = new RoutineStore(world.db, world.clock);
      this.turns = new TurnStore(world.db, streamLog);
      this.chats = new ChatStore(world.db);
      this.stores = CompanyStores.open(world.db, streamLog, world.clock);
      this.traces = new ColdTraceStore(tempDir.resolve("traces"), world.clock);
      Actor.run(
          Actor.system(),
          () -> new ProjectStore(world.db).upsert(DefaultCompanyTemplate.definition()));
      DefaultCompanyTemplate.register(world.db, DefaultCompanyTemplate.PROJECT, "v1");

      this.proactiveThreadId =
          stores
              .threads()
              .createProactiveThread(
                  world.adaId,
                  world.opsChannelId,
                  "Helios Desk",
                  ThreadStore.Visibility.CHANNEL,
                  "claude-code")
              .id();
      world.db.execute(
          "INSERT INTO thread_computers"
              + " (thread_id, project, workspace, state, template_version, since, shared)"
              + " VALUES (?1, 'acme', 'main', 'running', 'v1', ?2, 0)",
          proactiveThreadId,
          world.clock.instant());

      this.noComputerThreadId =
          stores
              .threads()
              .createProactiveThread(
                  world.adaId,
                  world.opsChannelId,
                  "No Computer Desk",
                  ThreadStore.Visibility.CHANNEL,
                  "claude-code")
              .id();

      this.expectedSockDir = CompanySocketMount.hostDirFor(sockRoot, "acme-main");
      var shell =
          new ScriptedShellExecutor()
              .onOk("incus config device show acme-main", "")
              .onOk(
                  "incus config device add acme-main sail-company-sock disk source="
                      + expectedSockDir
                      + " path="
                      + CompanySocketMount.CONTAINER_DIR,
                  "");
      this.hub =
          new CompanySocketHub(
              stores,
              new ThreadAgents(world.db, streamLog),
              routines,
              shell,
              tempDir.resolve("locks"),
              sockRoot,
              (c, o) -> {});
      this.lifecycle = new MainLoopLifecycle(stores.threads(), wakes, hub, world.clock);
    } catch (RuntimeException e) {
      close();
      throw e;
    }
  }

  public static DualRuntimeWakeExecutorTestHelper open(Path tempDir) throws IOException {
    return new DualRuntimeWakeExecutorTestHelper(tempDir);
  }

  public WakeStores wakeStores() {
    return new WakeStores(
        wakes,
        routines,
        stores.threads(),
        turns,
        chats,
        catalog,
        traces,
        stores.inbox(),
        world.clock);
  }

  public RoutineTypes.ClaimedRun createAndClaimBudgetedRoutine(
      String slug, long budgetCents, RoutineTypes.ApprovalPolicy policy) {
    var created =
        routines
            .create(
                world.adaId,
                new RoutineTypes.CreateSpec(
                    slug,
                    "Helios Routine " + slug,
                    null,
                    true,
                    RoutineTypes.TriggerKind.MANUAL,
                    null,
                    "UTC",
                    world.opsChannelId,
                    world.adaId,
                    "claude-code",
                    "Check status",
                    RoutineTypes.ThreadMode.REUSE_THREAD,
                    budgetCents,
                    policy,
                    null,
                    false),
                true)
            .value()
            .routine();
    var claimed =
        routines.claimManual(world.adaId, created.id(), true, world.clock.instant()).orElseThrow();
    routines.attachThread(claimed.run().id(), created.id(), proactiveThreadId, true);
    return claimed;
  }

  public void enableCompanyCloak() {
    catalog.updateSettings(false, null, true, false, streamLog, world.clock);
  }

  public List<ThreadMessages.Message> messagesIn(String threadId) {
    return stores.messages().messages(world.adaId, threadId, null, 20).value().messages();
  }

  public long chatItemCount() {
    return world.db.read(
        () -> world.db.queryOne("SELECT COUNT(*) FROM chat_items", r -> r.integer(0)).orElse(0L));
  }

  public boolean isTurnOpen(String threadId) {
    return stores.threads().findShared(threadId).orElseThrow().turnOpen();
  }

  public int inboxCount() {
    return stores.inbox().page(world.adaId, null, 20).value().items().size();
  }

  public String approvalKeyOf(String approvalRequestId) {
    return AskStore.approvalKeyOf(approvalRequestId);
  }

  public RoutineTypes.RunStatus routineRunStatus(String runId) {
    return routines.findRunById(runId).orElseThrow().status();
  }

  public int routineConsecutiveFailures(String routineId) {
    return routines.findById(routineId).orElseThrow().consecutiveFailures();
  }

  public void setComputerState(String threadId, String state) {
    world.db.execute(
        "UPDATE thread_computers SET state = ?1 WHERE thread_id = ?2", state, threadId);
  }

  public void makeWakeDueNow(String wakeId) {
    world.db.execute(
        "UPDATE agent_wakes SET available_at = ?1 WHERE id = ?2",
        world.clock.instant().minusSeconds(1),
        wakeId);
  }

  public Sqlite db() {
    return world.db;
  }

  public DatabaseCatalog catalog() {
    return catalog;
  }

  public WakeStore wakes() {
    return wakes;
  }

  public ColdTraceStore traces() {
    return traces;
  }

  public MainLoopLifecycle lifecycle() {
    return lifecycle;
  }

  public InstantSource clock() {
    return world.clock;
  }

  public String ownerId() {
    return world.adaId;
  }

  public String threadId() {
    return proactiveThreadId;
  }

  public String noComputerThreadId() {
    return noComputerThreadId;
  }

  public String otherThreadId() {
    return world.otherThreadId;
  }

  public Path expectedSockDir() {
    return expectedSockDir;
  }

  @Override
  public void close() {
    if (lifecycle != null) {
      lifecycle.close();
    }
    if (traces != null) {
      traces.close();
    }
    if (world != null) {
      world.close();
    }
    deleteQuietly(sockRoot);
  }

  private static void deleteQuietly(Path root) {
    if (root == null || !Files.exists(root)) {
      return;
    }
    try (var walk = Files.walk(root)) {
      for (var path : walk.sorted(Comparator.reverseOrder()).toList()) {
        Files.deleteIfExists(path);
      }
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }
}
