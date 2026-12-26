/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.helios.ColdTraceSessionStore;
import ai.singlr.sail.helios.DualRuntimeWakeExecutor;
import ai.singlr.sail.helios.HeliosWakeExecutor;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.traces.ColdTraceStore;
import java.util.Objects;
import java.util.function.BooleanSupplier;
import java.util.function.Function;

/**
 * Production main-loop wiring bundle: sweeps stale company sockets on boot, opens {@link
 * ColdTraceStore}, {@link CompanySocketHub}, and {@link MainLoopLifecycle}, and constructs the live
 * multi-worker {@link WakeWorker}. Lives in {@code ai.singlr.sail.mainloop} so command classes
 * never directly instantiate stores.
 */
public final class MainLoopOnTheBox implements AutoCloseable {

  private final MainLoopInputs inputs;
  private final CompanyStores companyStores;
  private final CompanySocketHub sockets;
  private final MainLoopLifecycle lifecycle;
  private final ColdTraceStore traces;

  private MainLoopOnTheBox(
      MainLoopInputs inputs,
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

  public static MainLoopOnTheBox open(MainLoopInputs inputs) {
    Objects.requireNonNull(inputs, "inputs");
    CompanySocketHub.sweepStaleSocketsQuietly(inputs.companySocketsDir());
    var traces = new ColdTraceStore(inputs.tracesDir(), inputs.clock());
    var companyStores =
        CompanyStores.open(
            inputs.db(),
            inputs.streamLog(),
            inputs.clock(),
            inputs.oauthClient(),
            inputs.shell(),
            inputs.documents());
    companyStores.knowledge().purgeTrashedOlderThanDays(30);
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
      lifecycle.close();
    } finally {
      traces.close();
    }
  }
}
