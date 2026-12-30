/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SnapshotBackend;
import ai.singlr.sail.engine.SnapshotManager;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class CheckpointServiceTest {

  @TempDir Path tempDir;

  private PortalsDocsBench bench;
  private RecordingTurns turns;
  private List<List<String>> snapshotCommands;
  private AtomicBoolean failSnapshotCreate;
  private AtomicBoolean failSnapshotRestore;
  private AtomicBoolean failSnapshotDelete;
  private AtomicBoolean interruptSnapshot;

  @BeforeEach
  void setUp() throws Exception {
    snapshotCommands = new ArrayList<>();
    failSnapshotCreate = new AtomicBoolean();
    failSnapshotRestore = new AtomicBoolean();
    failSnapshotDelete = new AtomicBoolean();
    interruptSnapshot = new AtomicBoolean();
    turns = new RecordingTurns();

    ShellExec snapshotShell =
        new ShellExec() {
          @Override
          public Result exec(List<String> cmd) throws InterruptedException {
            return run(cmd);
          }

          @Override
          public Result exec(List<String> cmd, Path workDir, Duration timeout)
              throws InterruptedException {
            return run(cmd);
          }

          @Override
          public boolean isDryRun() {
            return false;
          }

          private Result run(List<String> cmd) throws InterruptedException {
            snapshotCommands.add(cmd);
            if (interruptSnapshot.get()) {
              throw new InterruptedException("interrupted");
            }
            if (cmd.contains("create") && failSnapshotCreate.get()) {
              return new Result(1, "", "zfs create failed");
            }
            if (cmd.contains("restore") && failSnapshotRestore.get()) {
              return new Result(1, "", "zfs restore failed");
            }
            if (cmd.contains("delete") && failSnapshotDelete.get()) {
              return new Result(1, "", "zfs delete failed");
            }
            return new Result(0, "", "");
          }
        };

    bench =
        new PortalsDocsBench(
            tempDir,
            RecordingTurns.emptyBackend(Optional.of("deadbeef1234")),
            (c, p) -> {
              throw new IOException("unused");
            },
            snapshotShell,
            turns,
            1024,
            1024);
    bench.setComputer("acme", "ws1", "running");
  }

  @AfterEach
  void tearDown() {
    if (bench != null) {
      bench.close();
    }
  }

  @Test
  void createsListsRestoresWithSafetySnapshotAndDeletesCheckpoints() throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/computer/checkpoints";

    var initial = bench.send("GET", base, bench.ownerToken, null, null);
    assertEquals(200, initial.statusCode());
    assertNotNull(initial.headers().firstValue("Seq").orElse(null));
    assertEquals(List.of(), PortalsDocsBench.json(initial).get("checkpoints"));

    var createdRes =
        bench.send("POST", base, bench.ownerToken, null, "{\"label\":\"before refactor\"}");
    assertEquals(201, createdRes.statusCode());
    assertNotNull(createdRes.headers().firstValue("Seq").orElse(null));
    @SuppressWarnings("unchecked")
    var created = (Map<String, Object>) PortalsDocsBench.json(createdRes).get("checkpoint");
    var cpId = (String) created.get("id");
    var snapName = (String) created.get("snapshot_name");
    assertTrue(snapName.matches("cp-20261214220000-[0-9a-f]{8}"), snapName);
    assertEquals("manual", created.get("kind"));
    assertEquals("before refactor", created.get("label"));
    assertEquals("deadbeef1234", created.get("git_head"));
    assertTrue(turns.locks.get() >= 1);

    bench.clock.advance(Duration.ofSeconds(5));
    var restoredRes =
        bench.send("POST", base + "/" + cpId + ":restore", bench.ownerToken, null, "{}");
    assertEquals(200, restoredRes.statusCode());
    assertNotNull(restoredRes.headers().firstValue("Seq").orElse(null));
    var restoreBody = PortalsDocsBench.json(restoredRes);
    @SuppressWarnings("unchecked")
    var safety = (Map<String, Object>) restoreBody.get("safety_checkpoint");
    assertEquals("pre_restore", safety.get("kind"));
    assertEquals("Before restoring before refactor", safety.get("label"));

    var createIdx = -1;
    var restoreIdx = -1;
    for (var i = 0; i < snapshotCommands.size(); i++) {
      var cmd = snapshotCommands.get(i);
      if (cmd.contains("create") && cmd.contains(safety.get("snapshot_name"))) {
        createIdx = i;
      }
      if (cmd.contains("restore") && cmd.contains(snapName)) {
        restoreIdx = i;
      }
    }
    assertTrue(createIdx >= 0 && restoreIdx > createIdx, "safety snapshot runs before restore");

    var messages =
        bench
            .stores
            .messages()
            .messages(bench.ownerId, bench.threadId, null, 20)
            .value()
            .messages();
    assertTrue(
        messages.stream()
            .anyMatch(
                m ->
                    m.kind() == ThreadMessages.MessageKind.NOTE
                        && m.authorId().equals("sail")
                        && m.text().contains("Restored computer to checkpoint before refactor")));

    var listed = bench.send("GET", base, bench.ownerToken, null, null);
    @SuppressWarnings("unchecked")
    var items = (List<Map<String, Object>>) PortalsDocsBench.json(listed).get("checkpoints");
    assertEquals(2, items.size());

    var deleted = bench.send("DELETE", base + "/" + cpId, bench.ownerToken, null, null);
    assertEquals(200, deleted.statusCode());
    assertEquals(cpId, PortalsDocsBench.json(deleted).get("id"));
    assertEquals(
        404, bench.send("DELETE", base + "/" + cpId, bench.ownerToken, null, null).statusCode());
  }

  @Test
  void refusesRestoreWhenTurnOpenWaitsForInterruptCloseAndRefusesOnTimeout() throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/computer/checkpoints";
    var createdRes = bench.send("POST", base, bench.ownerToken, null, "{}");
    @SuppressWarnings("unchecked")
    var cp = (Map<String, Object>) PortalsDocsBench.json(createdRes).get("checkpoint");
    var cpId = (String) cp.get("id");

    bench.openTurn();

    var refused = bench.send("POST", base + "/" + cpId + ":restore", bench.ownerToken, null, "{}");
    assertEquals(409, refused.statusCode());
    assertEquals(0, turns.interrupts.get());

    var stuck =
        bench.send(
            "POST", base + "/" + cpId + ":restore", bench.ownerToken, null, "{\"interrupt\":true}");
    assertEquals(409, stuck.statusCode(), "refuses when interrupted turn does not close in time");
    assertEquals(1, turns.interrupts.get());

    turns.onInterrupt =
        () ->
            Thread.ofVirtual()
                .start(
                    () -> {
                      try {
                        Thread.sleep(Duration.ofMillis(25));
                        bench.closeTurn();
                      } catch (InterruptedException ignored) {
                        Thread.currentThread().interrupt();
                      }
                    });
    var allowed =
        bench.send(
            "POST", base + "/" + cpId + ":restore", bench.ownerToken, null, "{\"interrupt\":true}");
    assertEquals(200, allowed.statusCode());
    assertEquals(2, turns.interrupts.get());

    turns.onInterrupt = () -> Thread.currentThread().interrupt();
    bench.openTurn();
    assertEquals(
        409,
        bench
            .send(
                "POST",
                base + "/" + cpId + ":restore",
                bench.ownerToken,
                null,
                "{\"interrupt\":true}")
            .statusCode(),
        "interrupted wait while stopping turn returns 409");
    bench.closeTurn();
    turns.onInterrupt = () -> {};

    turns.onBeforeLock = bench::openTurn;
    assertEquals(
        409,
        bench
            .send("POST", base + "/" + cpId + ":restore", bench.ownerToken, null, "{}")
            .statusCode(),
        "turn opened right before lock is caught inside underLock");
    turns.onBeforeLock = () -> {};
    bench.closeTurn();
  }

  @Test
  void rollsBackOrphanedSafetySnapshotOnRestoreFailureAndEnforcesHoldsAndCleanup()
      throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/computer/checkpoints";
    var createdRes = bench.send("POST", base, bench.ownerToken, null, "{\"label\":\"good\"}");
    @SuppressWarnings("unchecked")
    var cpId =
        (String)
            ((Map<String, Object>) PortalsDocsBench.json(createdRes).get("checkpoint")).get("id");

    var beforeCount = bench.checkpoints.list(bench.threadId).size();
    snapshotCommands.clear();
    failSnapshotRestore.set(true);
    var failed = bench.send("POST", base + "/" + cpId + ":restore", bench.ownerToken, null, "{}");
    assertEquals(500, failed.statusCode());
    failSnapshotRestore.set(false);
    assertEquals(
        beforeCount,
        bench.checkpoints.list(bench.threadId).size(),
        "failed restore rolls back pre_restore DB row");
    assertTrue(
        snapshotCommands.stream().anyMatch(cmd -> cmd.contains("delete")),
        "failed restore deletes pre_restore ZFS snapshot");

    turns.holds = false;
    assertEquals(409, bench.send("POST", base, bench.ownerToken, null, "{}").statusCode());
    assertEquals(
        409,
        bench
            .send("POST", base + "/" + cpId + ":restore", bench.ownerToken, null, "{}")
            .statusCode());
    assertEquals(
        409, bench.send("DELETE", base + "/" + cpId, bench.ownerToken, null, null).statusCode());
    turns.holds = true;

    for (var i = 0; i < CheckpointStore.MAX_PRE_RESTORE + 1; i++) {
      bench.clock.advance(Duration.ofSeconds(1));
      bench.checkpoints.insert(
          bench.threadId,
          "cp-pre-" + i,
          CheckpointStore.Kind.PRE_RESTORE,
          "old",
          null,
          null,
          bench.ownerId);
    }
    bench.clock.advance(Duration.ofSeconds(1));
    assertEquals(
        200,
        bench
            .send("POST", base + "/" + cpId + ":restore", bench.ownerToken, null, "{}")
            .statusCode());
    assertEquals(
        CheckpointStore.MAX_PRE_RESTORE,
        bench.checkpoints.countByKind(bench.threadId, CheckpointStore.Kind.PRE_RESTORE));

    bench.setComputer("acme", "ws1", "stopped");
    assertTrue(
        bench
            .stores
            .computers()
            .moved(bench.threadId, ComputerStore.State.STOPPED, ComputerStore.State.GONE));
    assertEquals(
        List.of(),
        bench.checkpoints.list(bench.threadId),
        "deleting thread computer cleans up thread_checkpoints rows");
  }

  @Test
  void enforcesOwnerOnlyManualCapValidationAndSnapshotErrors() throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/computer/checkpoints";

    assertEquals(403, bench.send("GET", base, bench.adminToken, null, null).statusCode());
    assertEquals(403, bench.send("GET", base, bench.otherToken, null, null).statusCode());
    assertEquals(403, bench.send("POST", base, bench.adminToken, null, "{}").statusCode());
    assertEquals(403, bench.send("POST", base, bench.ownerViewerToken, null, "{}").statusCode());
    assertEquals(
        422, bench.send("POST", base, bench.ownerToken, null, "{\"unknown\":1}").statusCode());
    assertEquals(
        422, bench.send("POST", base, bench.ownerToken, null, "{\"label\":123}").statusCode());
    assertEquals(
        422,
        bench
            .send("POST", base, bench.ownerToken, null, "{\"label\":\"" + "a".repeat(201) + "\"}")
            .statusCode());
    assertEquals(
        422,
        bench
            .send(
                "POST",
                base + "/cp_missing:restore",
                bench.ownerToken,
                null,
                "{\"interrupt\":\"no\"}")
            .statusCode());
    assertEquals(
        404,
        bench
            .send("POST", base + "/cp_missing:restore", bench.ownerToken, null, "{}")
            .statusCode());

    failSnapshotCreate.set(true);
    assertEquals(500, bench.send("POST", base, bench.ownerToken, null, "{}").statusCode());
    failSnapshotCreate.set(false);
    interruptSnapshot.set(true);
    assertEquals(500, bench.send("POST", base, bench.ownerToken, null, "{}").statusCode());
    interruptSnapshot.set(false);

    var longLabel = "x".repeat(195);
    var longRes =
        bench.send("POST", base, bench.ownerToken, null, "{\"label\":\"" + longLabel + "\"}");
    @SuppressWarnings("unchecked")
    var longId =
        (String) ((Map<String, Object>) PortalsDocsBench.json(longRes).get("checkpoint")).get("id");
    var longRestore =
        bench.send("POST", base + "/" + longId + ":restore", bench.ownerToken, null, "{}");
    assertEquals(200, longRestore.statusCode());
    @SuppressWarnings("unchecked")
    var longSafety =
        (Map<String, Object>) PortalsDocsBench.json(longRestore).get("safety_checkpoint");
    assertEquals(CheckpointStore.MAX_LABEL_LENGTH, ((String) longSafety.get("label")).length());

    var ok = bench.send("POST", base, bench.ownerToken, null, "{}");
    @SuppressWarnings("unchecked")
    var cpId =
        (String) ((Map<String, Object>) PortalsDocsBench.json(ok).get("checkpoint")).get("id");
    failSnapshotDelete.set(true);
    assertEquals(
        500, bench.send("DELETE", base + "/" + cpId, bench.ownerToken, null, null).statusCode());
    failSnapshotDelete.set(false);

    for (var i = 1; i < CheckpointStore.MAX_MANUAL; i++) {
      bench.checkpoints.insert(
          bench.threadId,
          "cp-seed-" + i,
          CheckpointStore.Kind.MANUAL,
          "seed",
          null,
          null,
          bench.ownerId);
    }
    assertEquals(409, bench.send("POST", base, bench.ownerToken, null, "{}").statusCode());

    bench.setComputer("acme", "ws1", "stopped");
    assertEquals(409, bench.send("POST", base, bench.ownerToken, null, "{}").statusCode());
    bench.setComputer("acme", "ws1", "gone");
    assertEquals(
        200, bench.send("DELETE", base + "/" + cpId, bench.ownerToken, null, null).statusCode());
  }

  @Test
  void autoPreTurnCheckpointUsesShortTimeoutKeepsRowOnDeleteFailureAndNeverFailsATurn() {
    var deletedSnaps = new ArrayList<String>();
    var seenTimeouts = new ArrayList<Duration>();
    var failAll = new AtomicBoolean(false);
    var deleteError = new AtomicReference<String>(null);
    var shell =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            return exec(command, null, Duration.ZERO);
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout) {
            seenTimeouts.add(timeout);
            if (failAll.get()) {
              return new Result(1, "", "incus unavailable");
            }
            if (command.contains("delete")) {
              var err = deleteError.get();
              if (err != null) {
                return new Result(1, "", err);
              }
              deletedSnaps.add(command.getLast());
            }
            return new Result(0, "", "");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var hook =
        CheckpointService.autoHook(
            bench.checkpoints,
            new SnapshotManager(shell, tempDir.resolve("auto-locks")),
            RecordingTurns.emptyBackend(Optional.of("abc999")),
            bench.clock);
    var computer =
        new ThreadStore.Computer(
            "acme",
            "main",
            ComputerStore.State.RUNNING,
            "v1",
            bench.clock.instant(),
            false,
            null,
            null,
            null,
            null,
            0,
            false);

    for (var i = 1; i <= 22; i++) {
      bench.clock.advance(Duration.ofSeconds(1));
      hook.beforeTurn(bench.threadId, "acme", "main", bench.ownerId, "turn-" + i, "claude-code");
    }

    assertEquals(
        20, bench.checkpoints.countByKind(bench.threadId, CheckpointStore.Kind.AUTO_PRE_TURN));
    var latestAuto = bench.checkpoints.list(bench.threadId).getFirst();
    assertEquals("claude-code", latestAuto.agent());
    assertEquals("Claude Code", latestAuto.agentName());
    assertEquals(2, deletedSnaps.size());
    assertTrue(
        seenTimeouts.stream().allMatch(CheckpointSnapshots.AUTO_TIMEOUT::equals),
        "auto-checkpoint uses short explicit timeout");

    var interruptedShell =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) throws InterruptedException {
            throw new InterruptedException("interrupted");
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout)
              throws InterruptedException {
            throw new InterruptedException("interrupted");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var interruptedSnaps = new SnapshotManager(interruptedShell, tempDir.resolve("int-locks"));
    CheckpointSnapshots.captureAutoPreTurn(
        bench.checkpoints,
        interruptedSnaps,
        RecordingTurns.emptyBackend(Optional.empty()),
        bench.clock,
        bench.threadId,
        "acme",
        "main",
        bench.ownerId,
        "turn-int");
    assertTrue(Thread.interrupted(), "captureAutoPreTurn restores interrupt flag");
    assertFalse(
        CheckpointSnapshots.deleteIfPresent(
            interruptedSnaps, "acme", "cp-int", CheckpointSnapshots.AUTO_TIMEOUT));
    assertTrue(Thread.interrupted(), "deleteIfPresent restores interrupt flag");

    var rollbackDeletes = new ArrayList<String>();
    var rollbackShell =
        RecordingTurns.shellFor(
            cmd -> {
              if (cmd.contains("delete")) {
                rollbackDeletes.add(cmd.getLast());
              }
              return new ShellExec.Result(0, "", "");
            });
    var rollbackSnaps = new SnapshotManager(rollbackShell, tempDir.resolve("rb-locks"));
    var ops =
        new CheckpointSnapshots(
            bench.checkpoints,
            rollbackSnaps,
            RecordingTurns.emptyBackend(Optional.empty()),
            bench.clock);
    assertThrows(
        RuntimeException.class,
        () ->
            ops.createAndRecord(
                "acme", "missing-thread", CheckpointStore.Kind.MANUAL, "x", null, bench.ownerId));
    assertEquals(1, rollbackDeletes.size(), "createAndRecord deletes snapshot when insert fails");
    CheckpointSnapshots.captureAutoPreTurn(
        bench.checkpoints,
        rollbackSnaps,
        RecordingTurns.emptyBackend(Optional.empty()),
        bench.clock,
        "missing-thread",
        "acme",
        "main",
        bench.ownerId,
        "turn-rb");
    assertEquals(2, rollbackDeletes.size(), "auto-checkpoint deletes snapshot when insert fails");

    deleteError.set("storage busy");
    bench.clock.advance(Duration.ofSeconds(1));
    hook.beforeTurn(
        bench.threadId, "acme", "main", bench.ownerId, "turn-prune-fail", "claude-code");
    assertEquals(
        21,
        bench.checkpoints.countByKind(bench.threadId, CheckpointStore.Kind.AUTO_PRE_TURN),
        "keeps DB row when snapshot delete fails so next prune retries");

    deleteError.set("Error: Snapshot not found");
    bench.clock.advance(Duration.ofSeconds(1));
    hook.beforeTurn(
        bench.threadId, "acme", "main", bench.ownerId, "turn-prune-gone", "claude-code");
    assertEquals(
        20,
        bench.checkpoints.countByKind(bench.threadId, CheckpointStore.Kind.AUTO_PRE_TURN),
        "removes DB row when snapshot is already not found");

    failAll.set(true);
    hook.beforeTurn(bench.threadId, "acme", "main", bench.ownerId, "turn-fail-soft", "claude-code");
    assertEquals(
        20, bench.checkpoints.countByKind(bench.threadId, CheckpointStore.Kind.AUTO_PRE_TURN));
    assertEquals("acme", PortalsAndDocs.containerName(computer));
  }

  @Test
  void threadTurnsOnTheBoxWiresCheckpointShellAndBoundedLock() throws Exception {
    var shell = new ScriptedShellExecutor();
    var chatDir = Files.createDirectories(tempDir.resolve("chat"));
    var chatBench = new ChatBench(chatDir);
    try (var wired =
        ThreadTurnsOnTheBox.open(
            bench.stores,
            chatBench.host,
            bench.db,
            new BoxInstances(shell),
            new FakeComputers().machines(),
            shell)) {
      var ran = new AtomicBoolean(false);
      wired.underLock(bench.threadId, () -> ran.set(true));
      assertTrue(ran.get());
      var ranNone = new AtomicBoolean(false);
      MessagingRouter.Turns.none(bench.stores).underLock(bench.threadId, () -> ranNone.set(true));
      assertTrue(ranNone.get());
      assertFalse(MessagingRouter.Turns.none(bench.stores).holds("p", "acme", "ws", null));
    } finally {
      chatBench.close();
    }
  }

  @Test
  void captureAutoPreTurnSkipsPersonalMacSnapshotConflictQuietly() {
    var cpStore = new CheckpointStore(bench.db, bench.stores.clock());
    SnapshotBackend unsupportedBackend =
        new SnapshotBackend() {
          @Override
          public void create(String container, String name, Duration timeout) {
            throw new MessagingConflictException("personal_mac has no ZFS");
          }

          @Override
          public void restore(String container, String name, Duration timeout) {}

          @Override
          public void delete(String container, String name, Duration timeout) {}
        };
    CheckpointSnapshots.captureAutoPreTurn(
        cpStore,
        unsupportedBackend,
        RecordingTurns.emptyBackend(Optional.empty()),
        bench.stores.clock(),
        bench.threadId,
        "acme",
        "ws-mac",
        bench.ownerId,
        "turn-1");
    assertEquals(0, cpStore.countByKind(bench.threadId, CheckpointStore.Kind.AUTO_PRE_TURN));
  }
}
