/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.SnapshotBackend;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.time.Duration;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeoutException;

/**
 * Runner-aware {@link SnapshotBackend} routing ZFS checkpoint create/restore/delete RPCs to remote
 * {@code cloud_incus} runners, refusing {@code personal_mac} cleanly, and falling back to local
 * {@link ai.singlr.sail.engine.SnapshotManager} for local computers.
 */
public final class CompositeSnapshotBackend implements SnapshotBackend {

  private final SnapshotBackend local;
  private final RunnerStore runners;
  private final RunnerRegistry registry;

  public CompositeSnapshotBackend(
      SnapshotBackend local, RunnerStore runners, RunnerRegistry registry) {
    this.local = Objects.requireNonNull(local, "local");
    this.runners = Objects.requireNonNull(runners, "runners");
    this.registry = Objects.requireNonNull(registry, "registry");
  }

  @Override
  public void create(String containerName, String label, Duration timeout)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      local.create(containerName, label, timeout);
      return;
    }
    invoke(assigned.get(), "checkpoint.create", label, timeout);
  }

  @Override
  public void restore(String containerName, String label, Duration timeout)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      local.restore(containerName, label, timeout);
      return;
    }
    invoke(assigned.get(), "checkpoint.restore", label, timeout);
  }

  @Override
  public void delete(String containerName, String label, Duration timeout)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      local.delete(containerName, label, timeout);
      return;
    }
    invoke(assigned.get(), "checkpoint.delete", label, timeout);
  }

  private void invoke(
      RunnerStore.AssignedContainer target, String method, String label, Duration timeout)
      throws IOException, InterruptedException, TimeoutException {
    if (target.revoked()) {
      throw new IOException("Assigned runner has been revoked.");
    }
    if (target.runner().isPersonalMac()) {
      throw new MessagingConflictException("ZFS checkpoints require a Cloud Incus computer.");
    }
    try {
      RunnerRpc.invoke(
          registry,
          target.runner().id(),
          method,
          Map.of(
              "project",
              target.project(),
              "workspace",
              target.workspace(),
              "thread_id",
              target.threadId(),
              "label",
              label),
          timeout);
    } catch (IOException | InterruptedException | TimeoutException | MessagingConflictException e) {
      throw e;
    } catch (Exception e) {
      throw new IOException("Remote " + method + " failed: " + e.getMessage(), e);
    }
  }
}
