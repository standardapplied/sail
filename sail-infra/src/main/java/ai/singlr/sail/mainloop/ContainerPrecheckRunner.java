/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.PersonAuthMount;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.ThreadStore;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.function.BiFunction;
import java.util.function.Predicate;

/**
 * Production {@link PrecheckRunner} that executes zero-token routine precheck commands strictly
 * inside the target thread's isolated Incus container via {@link ContainerExec#asDevUser} (never on
 * the Sail server host). When a thread has no running local container yet (brand-new, stopped, or
 * remote runner), wakes the turn so normal computer bring-up proceeds.
 */
public final class ContainerPrecheckRunner implements PrecheckRunner {

  private final Duration timeout;
  private final int maxOutputBytes;
  private final BiFunction<String, String, List<String>> commandBuilder;
  private final Predicate<String> isRemoteThread;

  public ContainerPrecheckRunner() {
    this(ignored -> false);
  }

  public ContainerPrecheckRunner(Predicate<String> isRemoteThread) {
    this(
        PrecheckRunner.DEFAULT_TIMEOUT,
        PrecheckRunner.DEFAULT_MAX_OUTPUT_BYTES,
        ContainerPrecheckRunner::incusCommand,
        isRemoteThread);
  }

  ContainerPrecheckRunner(
      Duration timeout,
      int maxOutputBytes,
      BiFunction<String, String, List<String>> commandBuilder,
      Predicate<String> isRemoteThread) {
    this.timeout = Objects.requireNonNull(timeout, "timeout");
    this.maxOutputBytes = maxOutputBytes;
    this.commandBuilder = Objects.requireNonNull(commandBuilder, "commandBuilder");
    this.isRemoteThread = isRemoteThread == null ? ignored -> false : isRemoteThread;
  }

  @Override
  public PrecheckOutcome run(String command) {
    return PrecheckOutcome.wake("No target thread context for container precheck; waking.");
  }

  @Override
  public PrecheckOutcome run(ThreadStore.Thread thread, String command) {
    if (Strings.isBlank(command)) {
      return PrecheckOutcome.wake("No precheck command configured.");
    }
    if (thread == null || thread.computer() == null || !thread.computer().present()) {
      return PrecheckOutcome.wake("No thread container yet; waking to initialize.");
    }
    if (isRemoteThread.test(thread.id())) {
      return PrecheckOutcome.wake("Thread runs on a remote runner; waking directly.");
    }
    var computer = thread.computer();
    if (computer.state() != ComputerStore.State.RUNNING) {
      return PrecheckOutcome.wake(
          "Thread container is " + computer.state().wire() + "; waking to bring up.");
    }
    if (Strings.isBlank(computer.project()) || Strings.isBlank(computer.workspace())) {
      return PrecheckOutcome.wake("Thread container address incomplete; waking.");
    }
    var container = computer.project() + "-" + computer.workspace();
    if (PersonAuthMount.isTemplate(container) || !NameValidator.isValidProjectName(container)) {
      return PrecheckOutcome.wake("Thread container name is not precheck-eligible; waking.");
    }
    var runner =
        PrecheckRunner.withCommandBuilder(
            cmd -> commandBuilder.apply(container, cmd), timeout, maxOutputBytes);
    return runner.run(command);
  }

  static List<String> incusCommand(String container, String command) {
    return ContainerExec.asDevUser(
        container, ContainerExec.DEV_WORKSPACE, Map.of(), List.of("sh", "-c", command));
  }
}
