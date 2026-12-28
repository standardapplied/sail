/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.helios.ColdTraceSessionStore;
import ai.singlr.sail.helios.DualRuntimeWakeExecutor;
import ai.singlr.sail.helios.HeliosWakeExecutor;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.KnowledgeStore;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.traces.ColdTraceStore;
import java.time.Duration;
import java.util.Objects;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.function.BooleanSupplier;
import java.util.function.Function;

/**
 * Production main-loop wiring bundle: sweeps stale company sockets on boot, opens {@link
 * ColdTraceStore}, {@link CompanySocketHub}, and {@link MainLoopLifecycle}, and constructs the live
 * multi-worker {@link WakeWorker}. Lives in {@code ai.singlr.sail.mainloop} so command classes
 * never directly instantiate stores.
 */
public final class MainLoopOnTheBox implements AutoCloseable {

  static final int KNOWLEDGE_TRASH_RETENTION_DAYS = 30;
  static final Duration KNOWLEDGE_TRASH_PURGE_INTERVAL = Duration.ofHours(24);

  private final MainLoopInputs inputs;
  private final CompanyStores companyStores;
  private final CompanySocketHub sockets;
  private final MainLoopLifecycle lifecycle;
  private final ColdTraceStore traces;
  private final ScheduledExecutorService knowledgeTrashPurge;

  private MainLoopOnTheBox(
      MainLoopInputs inputs,
      CompanyStores companyStores,
      CompanySocketHub sockets,
      MainLoopLifecycle lifecycle,
      ColdTraceStore traces,
      ScheduledExecutorService knowledgeTrashPurge) {
    this.inputs = inputs;
    this.companyStores = companyStores;
    this.sockets = sockets;
    this.lifecycle = lifecycle;
    this.traces = traces;
    this.knowledgeTrashPurge = knowledgeTrashPurge;
  }

  public static MainLoopOnTheBox open(MainLoopInputs inputs) {
    return open(inputs, KNOWLEDGE_TRASH_PURGE_INTERVAL);
  }

  static MainLoopOnTheBox open(MainLoopInputs inputs, Duration trashPurgeInterval) {
    Objects.requireNonNull(inputs, "inputs");
    Objects.requireNonNull(trashPurgeInterval, "trashPurgeInterval");
    if (trashPurgeInterval.isZero() || trashPurgeInterval.isNegative()) {
      throw new IllegalArgumentException("trashPurgeInterval must be positive.");
    }
    CompanySocketHub.sweepStaleSocketsQuietly(inputs.companySocketsDir());
    var traces = new ColdTraceStore(inputs.tracesDir(), inputs.clock());
    var baseStores =
        CompanyStores.open(
            inputs.db(),
            inputs.streamLog(),
            inputs.clock(),
            inputs.oauthClient(),
            inputs.shell(),
            inputs.documents());
    var companyStores = baseStores.withRoutines(inputs.routines(), baseStores.triggers());
    Actor.run(Actor.system(), () -> purgeExpiredKnowledgeTrash(companyStores.knowledge()));
    var sockets =
        new CompanySocketHub(
            companyStores,
            new ThreadAgents(inputs.db(), inputs.streamLog()),
            inputs.routines(),
            inputs.shell(),
            inputs.locksDir(),
            inputs.companySocketsDir(),
            inputs.wakeSpawnedChild(),
            inputs.isRemoteThread());
    var lifecycle =
        new MainLoopLifecycle(companyStores.threads(), inputs.wakes(), sockets, inputs.clock());
    var knowledgeTrashPurge =
        startKnowledgeTrashPurge(companyStores.knowledge(), trashPurgeInterval);
    return new MainLoopOnTheBox(
        inputs, companyStores, sockets, lifecycle, traces, knowledgeTrashPurge);
  }

  private static ScheduledExecutorService startKnowledgeTrashPurge(
      KnowledgeStore knowledge, Duration interval) {
    var scheduler =
        Executors.newSingleThreadScheduledExecutor(
            Thread.ofVirtual().name("sail-knowledge-trash-purge-", 0).factory());
    var periodMs = Math.max(1L, interval.toMillis());
    scheduler.scheduleAtFixedRate(
        () -> Actor.run(Actor.system(), () -> purgeExpiredKnowledgeTrash(knowledge)),
        periodMs,
        periodMs,
        TimeUnit.MILLISECONDS);
    return scheduler;
  }

  private static void purgeExpiredKnowledgeTrash(KnowledgeStore knowledge) {
    try {
      knowledge.purgeTrashedOlderThanDays(KNOWLEDGE_TRASH_RETENTION_DAYS);
    } catch (RuntimeException e) {
      System.err.println("  [knowledge-trash-purge] pass failed: " + e);
    }
  }

  public MainLoopLifecycle lifecycle() {
    return lifecycle;
  }

  public ColdTraceStore traces() {
    return traces;
  }

  public Function<String, String> companySocketResolver() {
    return sockets::containerSocketPath;
  }

  public CompanySocketHub companySockets() {
    return sockets;
  }

  public WakeWorker createWakeWorker(
      SessionPreparer sessionPreparer,
      LiveWakeExecutor.ProactiveDispatcher dispatcher,
      BooleanSupplier isClosing,
      String leaseOwner) {
    var wakeStores =
        WakeStores.open(
            inputs.db(),
            inputs.streamLog(),
            inputs.wakes(),
            inputs.routines(),
            companyStores,
            traces,
            inputs.clock());
    var precheck = new ContainerPrecheckRunner(inputs.isRemoteThread());
    var harnessExecutor = new LiveWakeExecutor(dispatcher, lifecycle, isClosing);
    var sessionStore = ColdTraceSessionStore.of(traces);
    var heliosExecutor =
        new HeliosWakeExecutor(
            wakeStores.catalog(),
            sessionStore,
            lifecycle,
            inputs.clock(),
            isClosing,
            new ai.singlr.sail.capability.SkillRegistryStore(inputs.db(), inputs.clock()),
            inputs.wordsStreamFactory());
    var executor = new DualRuntimeWakeExecutor(harnessExecutor, heliosExecutor);
    return new WakeWorker(
        wakeStores,
        precheck,
        executor,
        sessionPreparer,
        leaseOwner,
        WakeWorker.DEFAULT_WORKER_COUNT);
  }

  @Override
  public void close() {
    try {
      knowledgeTrashPurge.close();
    } finally {
      try {
        lifecycle.close();
      } finally {
        traces.close();
      }
    }
  }
}
