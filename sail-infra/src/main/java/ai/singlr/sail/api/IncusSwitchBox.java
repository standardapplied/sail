/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerConfig;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.Workspaces;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Objects;

/**
 * The switch's side of this box's Incus ({@link SwitchBox}): the instances in one {@code incus
 * list}; a workspace held under the lock its starts, entries and stops take ({@link
 * Workspaces#holdIfFree}), and read again there as that one instance; its spec label written empty,
 * which every reader of the label takes as none.
 */
final class IncusSwitchBox implements SwitchBox {

  private static final Duration READ_AGAIN = Duration.ofSeconds(BoxInstances.LOOKUP_SECONDS);

  private final BoxInstances box;
  private final Workspaces workspaces;
  private final ContainerConfig config;

  /**
   * @param shell reads and writes Incus, always for real
   * @param locks the box's lock directory
   */
  IncusSwitchBox(ShellExec shell, Workspaces workspaces, Path locks) {
    this.box = new BoxInstances(Objects.requireNonNull(shell, "shell"));
    this.workspaces = Objects.requireNonNull(workspaces, "workspaces");
    this.config = new ContainerConfig(shell, Objects.requireNonNull(locks, "locks"));
  }

  @Override
  public List<BoxInstances.Instance> instances() throws Exception {
    return box.all();
  }

  @Override
  public boolean underLock(String name, Held held) throws Exception {
    var lock = workspaces.holdIfFree(name);
    if (lock.isEmpty()) {
      return false;
    }
    try (var mutex = lock.get()) {
      held.on(box.one(name, READ_AGAIN));
      return true;
    }
  }

  @Override
  public void unspec(String name) throws Exception {
    var cleared = config.set(name, List.of(BoxInstances.SPEC_KEY + "="));
    if (!cleared.ok()) {
      throw new IOException(
          "Workspace "
              + name
              + " keeps its spec label, so it is no thread's yet: "
              + cleared.reason());
    }
  }
}
