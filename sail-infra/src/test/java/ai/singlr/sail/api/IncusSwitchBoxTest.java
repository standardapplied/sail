/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The switch's side of a scripted Incus: the instances in one list, a workspace read again as that
 * one instance under the lock its starts and entries take, refused while another holds it, and its
 * spec label written empty. The real box is {@code SwitchIncusIT}'s.
 */
class IncusSwitchBoxTest {

  private static final String TRY =
      """
      {"name": "acme-try", "status": "Running", "type": "container",
       "config": {"user.sail.project": "acme", "user.sail.workspace": "try",
                  "user.sail.ready": "1", "user.sail.spec": "fix-login"}}""";

  @TempDir Path locks;

  /** Every instance is read in one list. */
  @Test
  void theInstancesAreOneList() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus list --format json", "[" + TRY + "]");

    var listed = box(shell).instances();

    assertEquals(List.of("acme-try"), listed.stream().map(BoxInstances.Instance::name).toList());
  }

  /**
   * A workspace is read again as that one instance under its lock; while another holds the lock,
   * nothing is read or done.
   */
  @Test
  void aWorkspaceIsReadAgainUnderItsLockUnlessAnotherHoldsIt() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus query /1.0/instances/acme-try", TRY);
    var box = box(shell);
    var seen = new ArrayList<Optional<BoxInstances.Instance>>();

    assertTrue(box.underLock("acme-try", seen::add));

    assertEquals(1, seen.size());
    assertEquals(
        Optional.of("fix-login"), seen.getFirst().orElseThrow().key(BoxInstances.SPEC_KEY));
    var workspaces = TestWorkspaces.over(shell, System::nanoTime, locks);
    var holding = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var holder =
        Thread.ofPlatform()
            .start(
                () -> {
                  try (var held = workspaces.holdIfFree("acme-try").orElseThrow()) {
                    holding.countDown();
                    release.await(30, TimeUnit.SECONDS);
                  } catch (Exception e) {
                    throw new IllegalStateException(e);
                  }
                });
    assertTrue(holding.await(30, TimeUnit.SECONDS));
    try {
      assertFalse(box.underLock("acme-try", seen::add));
    } finally {
      release.countDown();
      holder.join(TimeUnit.SECONDS.toMillis(30));
    }
    assertEquals(1, seen.size(), "nothing was read while another held it");
  }

  /** The spec label is written empty; a write Incus refuses says so. */
  @Test
  void theSpecLabelIsWrittenEmpty() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus config set acme-try");
    box(shell).unspec("acme-try");
    assertTrue(
        shell.invocations().contains("incus config set acme-try user.sail.spec="),
        shell.invocations()::toString);

    var refusing =
        new ScriptedShellExecutor().onFail("incus config set acme-try", "Error: not found");
    var refused = assertThrows(IOException.class, () -> box(refusing).unspec("acme-try"));
    assertEquals(
        "Workspace acme-try keeps its spec label, so it is no thread's yet: Error: not found",
        refused.getMessage());
  }

  private IncusSwitchBox box(ScriptedShellExecutor shell) {
    return new IncusSwitchBox(shell, TestWorkspaces.over(shell, System::nanoTime, locks), locks);
  }
}
