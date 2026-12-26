/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.SnapshotBackend;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.EnvironmentObjects;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.time.Duration;
import java.time.InstantSource;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Owner-only ZFS checkpoint and undo service backed by {@link CheckpointSnapshots} and {@link
 * CheckpointStore}. Serializes snapshot mutations under a request-bounded thread computer lock and
 * takes a {@code pre_restore} safety snapshot before restoring so undo itself is undoable.
 */
final class CheckpointService {

  static final String NOT_OWNER = "Only this thread's owner may manage its checkpoints.";
  static final String NOT_RUNNING = "This thread's computer is not running.";
  static final String REQUIRES_CLOUD_INCUS = "ZFS checkpoints require a Cloud Incus computer.";
  static final Duration DEFAULT_INTERRUPT_WAIT = Duration.ofSeconds(10);
  static final Duration DEFAULT_INTERRUPT_POLL = Duration.ofMillis(50);

  private record RestoreResult(
      CheckpointStore.Checkpoint target, CheckpointStore.Checkpoint safety) {}

  private final MessagingRouter.Stores stores;
  private final CheckpointStore checkpoints;
  private final CheckpointSnapshots ops;
  private final MessagingRouter.Turns turns;
  private final Duration interruptWait;
  private final Duration interruptPoll;

  CheckpointService(
      MessagingRouter.Stores stores,
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      DocumentBackend backend,
      MessagingRouter.Turns turns) {
    this(
        stores,
        checkpoints,
        snapshots,
        backend,
        turns,
        DEFAULT_INTERRUPT_WAIT,
        DEFAULT_INTERRUPT_POLL);
  }

  CheckpointService(
      MessagingRouter.Stores stores,
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      DocumentBackend backend,
      MessagingRouter.Turns turns,
      Duration interruptWait,
      Duration interruptPoll) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.checkpoints = Objects.requireNonNull(checkpoints, "checkpoints");
    this.ops = new CheckpointSnapshots(checkpoints, snapshots, backend, stores.clock());
    this.turns = Objects.requireNonNull(turns, "turns");
    this.interruptWait = Objects.requireNonNull(interruptWait, "interruptWait");
    this.interruptPoll = Objects.requireNonNull(interruptPoll, "interruptPoll");
  }

  ApiResponse list(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var threadId = params.get("thread");
    var owned = stores.computers().owned(personId, threadId, NOT_OWNER);
    requireCloudIncusComputer(owned.value().computer());
    var items = checkpoints.list(threadId).stream().map(CheckpointStore.Checkpoint::toMap).toList();
    return MessagingViews.positioned(Map.of("checkpoints", items), owned.seq());
  }

  ApiResponse create(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var label = parseLabel(JsonBody.readMap(exchange));
    var threadId = params.get("thread");
    var created = new AtomicReference<CheckpointStore.Checkpoint>();
    turns.underLock(
        threadId,
        () -> {
          requireCloudIncusComputer(
              stores.computers().owned(personId, threadId, NOT_OWNER).value().computer());
          var running =
              PortalsAndDocs.requireRunning(
                  stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
          if (checkpoints.countByKind(threadId, CheckpointStore.Kind.MANUAL)
              >= CheckpointStore.MAX_MANUAL) {
            throw new MessagingConflictException(
                "Manual checkpoint limit of "
                    + CheckpointStore.MAX_MANUAL
                    + " reached. Delete an older checkpoint first.");
          }
          created.set(
              ops.createAndRecord(
                  running.container(),
                  threadId,
                  CheckpointStore.Kind.MANUAL,
                  label,
                  null,
                  personId));
          stores.computers().setChangedFiles(threadId, 0);
          CheckpointStore.announceChanged(
              stores.streamLog(), threadId, personId, stores.clock().instant());
        });
    return MessagingViews.at(
        ApiResponse.created(Map.of("checkpoint", created.get().toMap())),
        stores.streamLog().position());
  }

  ApiResponse restore(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var interrupt = parseInterrupt(JsonBody.readMap(exchange));
    var threadId = params.get("thread");
    var id = params.get("id");
    requireCloudIncusComputer(
        stores.computers().owned(personId, threadId, NOT_OWNER).value().computer());
    var preCheck =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    requireCheckpoint(threadId, id);
    if (hasOpenTurn(personId, threadId, preCheck.computer())) {
      if (!interrupt) {
        throw turnOpenError();
      }
      turns.interrupt(personId, threadId);
      waitForTurnClose(personId, threadId, preCheck.computer());
    }
    var restored = new AtomicReference<RestoreResult>();
    turns.underLock(threadId, () -> restored.set(restoreLocked(personId, threadId, id)));
    return MessagingViews.positioned(
        Map.of(
            "checkpoint",
            restored.get().target().toMap(),
            "safety_checkpoint",
            restored.get().safety().toMap()),
        stores.streamLog().position());
  }

  ApiResponse delete(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var threadId = params.get("thread");
    var id = params.get("id");
    turns.underLock(
        threadId,
        () -> {
          var owned = stores.computers().owned(personId, threadId, NOT_OWNER);
          var computer = owned.value().computer();
          requireCloudIncusComputer(computer);
          var target = requireCheckpoint(threadId, id);
          if (computer != null && computer.present()) {
            if (!turns.holds(
                personId,
                computer.project(),
                computer.workspace(),
                computer.shared() ? null : threadId)) {
              throw new MessagingConflictException(ThreadComputers.GONE);
            }
            ops.deleteSnapshot(PortalsAndDocs.containerName(computer), target.snapshotName());
          }
          if (checkpoints.delete(threadId, id)) {
            CheckpointStore.announceChanged(
                stores.streamLog(), threadId, personId, stores.clock().instant());
          }
        });
    return MessagingViews.positioned(Map.of("id", id), stores.streamLog().position());
  }

  static TurnComputers.PreTurnHook autoHook(
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      DocumentBackend backend,
      InstantSource clock) {
    return autoHook(checkpoints, snapshots, backend, null, clock);
  }

  static TurnComputers.PreTurnHook autoHook(
      CheckpointStore checkpoints,
      SnapshotBackend snapshots,
      DocumentBackend backend,
      StreamLog streamLog,
      InstantSource clock) {
    return CheckpointSnapshots.autoHook(checkpoints, snapshots, backend, streamLog, clock);
  }

  private static void requireCloudIncusComputer(ThreadStore.Computer computer) {
    if (computer != null && RunnerStore.Kind.PERSONAL_MAC.wire().equals(computer.runnerKind())) {
      throw new MessagingConflictException(REQUIRES_CLOUD_INCUS);
    }
  }

  private RestoreResult restoreLocked(String personId, String threadId, String id) {
    requireCloudIncusComputer(
        stores.computers().owned(personId, threadId, NOT_OWNER).value().computer());
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    var target = requireCheckpoint(threadId, id);
    if (hasOpenTurn(personId, threadId, running.computer())) {
      throw turnOpenError();
    }
    var container = running.container();
    var display = target.label().isEmpty() ? target.snapshotName() : target.label();
    var safetyLabel = truncate("Before restoring " + display);
    var safety =
        ops.createAndRecord(
            container, threadId, CheckpointStore.Kind.PRE_RESTORE, safetyLabel, null, personId);
    ops.restoreOrRollback(container, threadId, target.snapshotName(), safety);
    ops.prunePreRestore(container, threadId);
    stores.computers().setChangedFiles(threadId, 0);
    stores
        .messages()
        .note(
            threadId,
            EnvironmentObjects.SAIL,
            "Restored computer to checkpoint "
                + display
                + " (safety checkpoint "
                + safety.snapshotName()
                + ").");
    CheckpointStore.announceChanged(
        stores.streamLog(), threadId, personId, stores.clock().instant());
    return new RestoreResult(target, safety);
  }

  private boolean hasOpenTurn(String personId, String threadId, ThreadStore.Computer computer) {
    return stores.threads().thread(personId, threadId).value().turnOpen()
        || stores.computers().turnIn(computer.project(), computer.workspace());
  }

  private void waitForTurnClose(String personId, String threadId, ThreadStore.Computer computer) {
    var deadlineNanos = System.nanoTime() + interruptWait.toNanos();
    while (hasOpenTurn(personId, threadId, computer)) {
      var remainingNanos = deadlineNanos - System.nanoTime();
      if (remainingNanos <= 0) {
        throw new ApiException(
            ErrorCode.TURN_OPEN,
            "Agent turn did not finish stopping before restoring.",
            "Wait a moment and retry the checkpoint restore.");
      }
      var sleepNanos = Math.min(remainingNanos, interruptPoll.toNanos());
      try {
        Thread.sleep(Duration.ofNanos(Math.max(1L, sleepNanos)));
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        throw new ApiException(
            ErrorCode.TURN_OPEN,
            "Interrupted while waiting for the agent turn to stop.",
            "Retry the checkpoint restore.");
      }
    }
  }

  private CheckpointStore.Checkpoint requireCheckpoint(String threadId, String id) {
    return checkpoints
        .find(threadId, id)
        .orElseThrow(() -> new ApiException(ErrorCode.NOT_FOUND, "Checkpoint not found."));
  }

  private static ApiException turnOpenError() {
    return new ApiException(
        ErrorCode.TURN_OPEN,
        "An agent turn is currently running in this thread.",
        "Pass interrupt: true to interrupt the turn before restoring.");
  }

  private static String parseLabel(Map<String, Object> body) {
    rejectUnknownFields(body, Set.of("label"));
    var raw = body.get("label");
    if (raw == null) {
      return "";
    }
    if (!(raw instanceof String text)) {
      throw new IllegalArgumentException("label must be a string.");
    }
    var trimmed = text.strip();
    if (trimmed.length() > CheckpointStore.MAX_LABEL_LENGTH) {
      throw new IllegalArgumentException(
          "Checkpoint label must be at most " + CheckpointStore.MAX_LABEL_LENGTH + " characters.");
    }
    return trimmed;
  }

  private static boolean parseInterrupt(Map<String, Object> body) {
    rejectUnknownFields(body, Set.of("interrupt"));
    var raw = body.get("interrupt");
    if (raw == null) {
      return false;
    }
    if (!(raw instanceof Boolean value)) {
      throw new IllegalArgumentException("interrupt must be a boolean.");
    }
    return value;
  }

  private static void rejectUnknownFields(Map<String, Object> body, Set<String> allowed) {
    for (var key : body.keySet()) {
      if (!allowed.contains(key)) {
        throw new IllegalArgumentException("Unknown field: " + key);
      }
    }
  }

  private static String truncate(String label) {
    return label.length() <= CheckpointStore.MAX_LABEL_LENGTH
        ? label
        : label.substring(0, CheckpointStore.MAX_LABEL_LENGTH);
  }
}
