/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.engine.CompanySocketMount;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.helios.ColdTraceSessionStore;
import ai.singlr.sail.helios.DualRuntimeWakeExecutor;
import ai.singlr.sail.helios.HeliosWakeExecutor;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.traces.ColdTraceStore;
import java.io.IOException;
import java.nio.file.Path;
import java.time.InstantSource;
import java.util.Objects;
import java.util.function.BiConsumer;
import java.util.function.BooleanSupplier;
import java.util.function.Function;
import java.util.function.Predicate;

/**
 * Production main-loop wiring bundle: sweeps stale company sockets on boot, opens {@link
 * ColdTraceStore}, {@link CompanySocketHub}, and {@link MainLoopLifecycle}, and constructs the live
 * multi-worker {@link WakeWorker}. Lives in {@code ai.singlr.sail.mainloop} so command classes
 * never directly instantiate stores.
 */
public final class MainLoopOnTheBox implements AutoCloseable {

  /** Input dependencies required to open the live main-loop subsystem. */
  public record Inputs(
      Sqlite db,
      StreamLog streamLog,
      RoutineStore routines,
      WakeStore wakes,
      InstantSource clock,
      ShellExec shell,
      Path locksDir,
      Path companySocketsDir,
      Path tracesDir,
      BiConsumer<String, String> wakeSpawnedChild,
      Predicate<String> isRemoteThread,
      OAuthTokenClient oauthClient,
      DocumentBackend documents) {

    public Inputs(
        Sqlite db,
        StreamLog streamLog,
        RoutineStore routines,
        WakeStore wakes,
        InstantSource clock,
        ShellExec shell,
        Path locksDir,
        Path companySocketsDir,
        Path tracesDir,
        BiConsumer<String, String> wakeSpawnedChild,
        Predicate<String> isRemoteThread) {
      this(
          db,
          streamLog,
          routines,
          wakes,
          clock,
          shell,
          locksDir,
          companySocketsDir,
          tracesDir,
          wakeSpawnedChild,
          isRemoteThread,
          null,
          null);
    }

    public Inputs(
        Sqlite db,
        StreamLog streamLog,
        RoutineStore routines,
        WakeStore wakes,
        InstantSource clock,
        ShellExec shell,
        Path locksDir,
        Path companySocketsDir,
        Path tracesDir,
        BiConsumer<String, String> wakeSpawnedChild,
        Predicate<String> isRemoteThread,
        OAuthTokenClient oauthClient) {
      this(
          db,
          streamLog,
          routines,
          wakes,
          clock,
          shell,
          locksDir,
          companySocketsDir,
          tracesDir,
          wakeSpawnedChild,
          isRemoteThread,
          oauthClient,
          null);
    }
  }

  private final Inputs inputs;
  private final CompanyStores companyStores;
  private final CompanySocketHub sockets;
  private final MainLoopLifecycle lifecycle;
  private final ColdTraceStore traces;

  private MainLoopOnTheBox(
      Inputs inputs,
      CompanyStores companyStores,
      CompanySocketHub sockets,
      MainLoopLifecycle lifecycle,
      ColdTraceStore traces) {
    this.inputs = inputs;
    this.companyStores = companyStores;
    this.sockets = sockets;
    this.lifecycle = lifecycle;
    this.traces = traces;
  }

  public static MainLoopOnTheBox open(Inputs inputs) {
    Objects.requireNonNull(inputs, "inputs");
    sweepQuietly(inputs.companySocketsDir());
    var traces = new ColdTraceStore(inputs.tracesDir(), inputs.clock());
    var docs =
        inputs.documents() != null ? inputs.documents() : new IncusDocumentBackend(inputs.shell());
    var companyStores =
        CompanyStores.open(inputs.db(), inputs.streamLog(), inputs.clock(), inputs.oauthClient())
            .withDocuments(docs);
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
    return new MainLoopOnTheBox(inputs, companyStores, sockets, lifecycle, traces);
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
    var catalog = new DatabaseCatalog(inputs.db());
    var wakeStores =
        new WakeStores(
            inputs.wakes(),
            inputs.routines(),
            new RoutineTriggerStore(inputs.db(), inputs.clock()),
            companyStores.threads(),
            new TurnStore(inputs.db(), inputs.streamLog()),
            new ChatStore(inputs.db()),
            catalog,
            traces,
            companyStores.inbox(),
            inputs.clock());
    var precheck = new ContainerPrecheckRunner(inputs.isRemoteThread());
    var harnessExecutor = new LiveWakeExecutor(dispatcher, lifecycle, isClosing);
    var sessionStore = ColdTraceSessionStore.of(traces);
    var heliosExecutor =
        new HeliosWakeExecutor(
            catalog,
            sessionStore,
            lifecycle,
            inputs.clock(),
            isClosing,
            new ai.singlr.sail.capability.SkillRegistryStore(inputs.db(), inputs.clock()));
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
      lifecycle.close();
    } finally {
      traces.close();
    }
  }

  private static void sweepQuietly(Path companySocketsDir) {
    try {
      CompanySocketMount.sweepStaleSockets(companySocketsDir);
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }
}
