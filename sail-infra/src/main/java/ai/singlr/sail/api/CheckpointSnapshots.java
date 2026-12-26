/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.SnapshotBackend;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.StreamLog;
import java.io.IOException;
import java.time.Duration;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.Locale;
import java.util.Objects;
import java.util.concurrent.TimeoutException;

/**
 * Snapshot lifecycle, rollback, retention pruning and pre-turn auto-checkpoint helpers for {@link
 * CheckpointService}.
 */
final class CheckpointSnapshots {

  static final Duration AUTO_TIMEOUT = Duration.ofSeconds(10);

  private static final DateTimeFormatter SNAPSHOT_TIME =
      DateTimeFormatter.ofPattern("yyyyMMddHHmmss").withZone(ZoneOffset.UTC);

  @FunctionalInterface
  private interface SnapshotOp {
    void run() throws IOException, InterruptedException, TimeoutException;
  }

  private final CheckpointStore checkpoints;
  private final SnapshotBackend snapshots;
  private final DocumentBackend backend;
  private final InstantSource clock;

  CheckpointSnapshots(
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      DocumentBackend backend,
      InstantSource clock) {
    this.checkpoints = Objects.requireNonNull(checkpoints, "checkpoints");
    this.snapshots = Objects.requireNonNull(snapshots, "snapshots");
    this.backend = Objects.requireNonNull(backend, "backend");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  CheckpointStore.Checkpoint createAndRecord(
      String container,
      String threadId,
      CheckpointStore.Kind kind,
      String label,
      String turnId,
      String personId) {
    var snapName = nextSnapshotName(clock);
    run("create", () -> snapshots.create(container, snapName));
    try {
      var gitHead = backend.gitHead(container).orElse(null);
      return checkpoints.insert(threadId, snapName, kind, label, gitHead, turnId, personId);
    } catch (RuntimeException failed) {
      deleteIfPresent(snapshots, container, snapName, AUTO_TIMEOUT);
      throw failed;
    }
  }

  void restoreOrRollback(
      String container, String threadId, String targetSnapshot, CheckpointStore.Checkpoint safety) {
    try {
      run("restore", () -> snapshots.restore(container, targetSnapshot));
    } catch (RuntimeException failed) {
      deleteIfPresent(snapshots, container, safety.snapshotName(), AUTO_TIMEOUT);
      checkpoints.delete(threadId, safety.id());
      throw failed;
    }
  }

  void deleteSnapshot(String container, String snapshotName) {
    run("delete", () -> snapshots.delete(container, snapshotName));
  }

  void prunePreRestore(String container, String threadId) {
    pruneExcess(
        checkpoints,
        snapshots,
        container,
        threadId,
        CheckpointStore.Kind.PRE_RESTORE,
        CheckpointStore.MAX_PRE_RESTORE,
        AUTO_TIMEOUT);
  }

  static TurnComputers.PreTurnHook autoHook(
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      DocumentBackend backend,
      StreamLog streamLog,
      InstantSource clock) {
    Objects.requireNonNull(checkpoints, "checkpoints");
    Objects.requireNonNull(snapshots, "snapshots");
    Objects.requireNonNull(backend, "backend");
    Objects.requireNonNull(clock, "clock");
    return (threadId, project, workspace, ownerId, turnId, agent) ->
        captureAutoPreTurn(
            checkpoints,
            snapshots,
            backend,
            streamLog,
            clock,
            threadId,
            project,
            workspace,
            ownerId,
            turnId,
            agent);
  }

  static void captureAutoPreTurn(
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      DocumentBackend backend,
      InstantSource clock,
      String threadId,
      String project,
      String workspace,
      String ownerId,
      String turnId) {
    captureAutoPreTurn(
        checkpoints,
        snapshots,
        backend,
        null,
        clock,
        threadId,
        project,
        workspace,
        ownerId,
        turnId,
        null);
  }

  static void captureAutoPreTurn(
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      DocumentBackend backend,
      StreamLog streamLog,
      InstantSource clock,
      String threadId,
      String project,
      String workspace,
      String ownerId,
      String turnId,
      String agent) {
    var container = PortalsAndDocs.containerName(project, workspace);
    var snapName = nextSnapshotName(clock);
    var created = false;
    try {
      snapshots.create(container, snapName, AUTO_TIMEOUT);
      created = true;
      var gitHead = backend.gitHead(container).orElse(null);
      checkpoints.insert(
          threadId,
          snapName,
          CheckpointStore.Kind.AUTO_PRE_TURN,
          "",
          gitHead,
          turnId,
          agent,
          ownerId);
      created = false;
      pruneExcess(
          checkpoints,
          snapshots,
          container,
          threadId,
          CheckpointStore.Kind.AUTO_PRE_TURN,
          CheckpointStore.MAX_AUTO_PRE_TURN,
          AUTO_TIMEOUT);
      CheckpointStore.announceChanged(streamLog, threadId, ownerId, clock.instant());
    } catch (MessagingConflictException unsupported) {
      // Personal Mac runners intentionally have no ZFS checkpoints; skip quietly.
      var unused = unsupported;
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      ApiLog.unexpected("auto-checkpoint before turn " + turnId, interrupted);
    } catch (Exception failed) {
      if (created) {
        deleteIfPresent(snapshots, container, snapName, AUTO_TIMEOUT);
      }
      ApiLog.unexpected("auto-checkpoint before turn " + turnId, failed);
    }
  }

  static String nextSnapshotName(InstantSource clock) {
    return "cp-" + SNAPSHOT_TIME.format(clock.instant()) + "-" + Secrets.hex(4);
  }

  private static void pruneExcess(
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      String container,
      String threadId,
      CheckpointStore.Kind kind,
      int maxKeep,
      Duration timeout) {
    for (var old : checkpoints.oldestExcess(threadId, kind, maxKeep)) {
      if (deleteIfPresent(snapshots, container, old.snapshotName(), timeout)) {
        checkpoints.delete(threadId, old.id());
      }
    }
  }

  static boolean deleteIfPresent(
      SnapshotBackend snapshots, String container, String snapshotName, Duration timeout) {
    try {
      snapshots.delete(container, snapshotName, timeout);
      return true;
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      ApiLog.unexpected("pruning checkpoint " + snapshotName, interrupted);
      return false;
    } catch (IOException | TimeoutException e) {
      var message = e.getMessage();
      if (message != null && message.toLowerCase(Locale.ROOT).contains("not found")) {
        return true;
      }
      ApiLog.unexpected("pruning checkpoint " + snapshotName, e);
      return false;
    }
  }

  private static void run(String action, SnapshotOp op) {
    try {
      op.run();
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new ApiException(
          ErrorCode.SNAPSHOT_FAILED, "Failed to " + action + " checkpoint snapshot.", e);
    } catch (IOException | TimeoutException e) {
      throw new ApiException(
          ErrorCode.SNAPSHOT_FAILED, "Failed to " + action + " checkpoint snapshot.", e);
    }
  }
}
