/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ContainerSailSetupTest {

  @TempDir Path locks;

  private static final String CONTAINER = "light-grid";
  private static final String PROBE = "cmp -s --";
  private static final ShellExec.Result OK = new ShellExec.Result(0, "", "");

  @Test
  void aVerifiedContainerIsAlreadyPresentAndRunsNoInstaller() throws Exception {
    var shell = new ScriptedShellExecutor(OK).onOk(PROBE);

    var result = ContainerSailSetup.ensureInstalled(shell, shell, CONTAINER, locks, null);

    assertEquals(ContainerSailSetup.Result.ALREADY_PRESENT, result);
    assertEquals(
        1,
        shell.invocations().size(),
        "a current container must cost only the single staleness probe");
  }

  @Test
  void theProbeVerifiesObservedContentsNotJustTheStamp() throws Exception {
    var shell = new ScriptedShellExecutor(OK).onOk(PROBE);

    ContainerSailSetup.ensureInstalled(shell, shell, CONTAINER, locks, null);

    var probe =
        shell.invocations().stream().filter(c -> c.contains(PROBE)).findFirst().orElseThrow();
    assertTrue(probe.contains(ContainerSailSetup.STAMP_PATH), "the probe must read the stamp");
    assertTrue(
        probe.contains(ContainerSailSetup.fingerprint()),
        "the probe must carry the expected fingerprint");
    ContainerSailSetup.installedFiles()
        .forEach(
            (path, content) -> {
              assertTrue(probe.contains(path), "the probe must check the installed file " + path);
              assertTrue(
                  probe.contains(content),
                  "the probe must compare " + path + " against this binary's payload");
            });
  }

  @Test
  void theSplitOverloadProbesOnTheObserverAndInstallsOnTheMutator() throws Exception {
    var probe = new ScriptedShellExecutor(OK).onFail(PROBE, "stale");
    var mutator = new ScriptedShellExecutor(OK);

    var result = ContainerSailSetup.ensureInstalled(probe, mutator, CONTAINER, locks, null);

    assertEquals(ContainerSailSetup.Result.UPDATED, result);
    assertTrue(
        probe.invocations().stream().allMatch(c -> c.contains(PROBE)),
        "the observer shell must carry only the staleness probe");
    assertTrue(
        mutator.invocations().stream().noneMatch(c -> c.contains(PROBE)),
        "the mutator shell must never carry the probe — a dry-run mutator would blind it");
    assertTrue(
        mutator.invocations().stream().anyMatch(c -> c.contains(SshdKeepalive.DROP_IN.path())),
        "installers must ride the mutator shell");
  }

  @Test
  void theSshdKeepaliveDropInIsMachineryInstalledAsRootAndVerifiedLikeTheRest() throws Exception {
    assertEquals(
        SshdKeepalive.DROP_IN.content(),
        ContainerSailSetup.installedFiles().get(SshdKeepalive.DROP_IN.path()),
        "the drop-in is a fingerprinted payload: a stale container heals it on the next probe");
    var shell = new ScriptedShellExecutor(OK).onFail(PROBE, "stale");

    ContainerSailSetup.ensureInstalled(shell, shell, CONTAINER, locks, null);

    var install =
        shell.invocations().stream()
            .filter(c -> c.contains(SshdKeepalive.DROP_IN.path()) && !c.contains(PROBE))
            .findFirst()
            .orElseThrow();
    assertTrue(install.startsWith("incus exec " + CONTAINER + " -- bash"), install);
    assertFalse(install.contains("--user 1000"), "sshd's config is root's to write: " + install);
  }

  @Test
  void aFailedVerificationInstallsEverythingAndStamps() throws Exception {
    var shell = new ScriptedShellExecutor(OK).onFail(PROBE, "No such file or directory");

    var result = ContainerSailSetup.ensureInstalled(shell, shell, CONTAINER, locks, null);

    assertEquals(ContainerSailSetup.Result.UPDATED, result);
    var commands = shell.invocations();
    assertTrue(
        commands.stream()
            .anyMatch(c -> c.contains(SshdKeepalive.DROP_IN.path()) && !c.contains(PROBE)),
        "sshd keepalive drop-in must be installed");
    assertTrue(
        commands.stream()
            .anyMatch(
                c ->
                    c.contains(ContainerSailSetup.fingerprint())
                        && c.endsWith(" " + ContainerSailSetup.STAMP_PATH)),
        "a full install must stamp the current fingerprint");
  }

  @Test
  void aTamperedPayloadReinstallsAndRestampsEvenWithACurrentStamp() throws Exception {
    var shell = new ScriptedShellExecutor(OK).onFail(PROBE, "");

    var result = ContainerSailSetup.ensureInstalled(shell, shell, CONTAINER, locks, null);

    assertEquals(ContainerSailSetup.Result.UPDATED, result);
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                c ->
                    c.contains(ContainerSailSetup.fingerprint())
                        && c.endsWith(" " + ContainerSailSetup.STAMP_PATH)),
        "the reinstall must rewrite the stamp to the current fingerprint");
  }

  @Test
  void fingerprintIsDeterministic() {
    assertEquals(ContainerSailSetup.fingerprint(), ContainerSailSetup.fingerprint());
    assertEquals(
        ContainerSailSetup.fingerprint(),
        ContainerSailSetup.fingerprintOf(ContainerSailSetup.installedFiles()));
  }

  @Test
  void fingerprintChangesWhenAnySinglePayloadChanges() {
    var baseline = ContainerSailSetup.fingerprint();
    for (var path : ContainerSailSetup.installedFiles().keySet()) {
      var mutated = ContainerSailSetup.installedFiles();
      mutated.put(path, mutated.get(path) + "\n# drift");
      assertNotEquals(
          baseline,
          ContainerSailSetup.fingerprintOf(mutated),
          "a change to " + path + " must change the fingerprint");
    }
  }

  @Test
  void fingerprintCoversEveryInstalledFile() {
    var files = ContainerSailSetup.installedFiles();

    assertEquals(List.of(SshdKeepalive.DROP_IN.path()), List.copyOf(files.keySet()));
    files.forEach((path, content) -> assertFalse(content.isBlank(), path + " has no payload"));
  }

  @Test
  void fingerprintDependsOnPathOrderAndBoundaries() {
    var files = new LinkedHashMap<String, String>();
    files.put("/a", "one");
    files.put("/b", "two");
    var swapped = new LinkedHashMap<String, String>();
    files.reversed().forEach(swapped::put);

    assertNotEquals(
        ContainerSailSetup.fingerprintOf(files),
        ContainerSailSetup.fingerprintOf(swapped),
        "the hash is over ordered (path, content) pairs, so order is part of the content");
  }

  @Test
  void aFailedStampWriteFailsLoud() {
    var shell =
        new ScriptedShellExecutor(OK)
            .onFail(PROBE, "missing")
            .onFail(ContainerSailSetup.STAMP_PATH, "read-only filesystem");

    assertThrows(
        IOException.class,
        () -> ContainerSailSetup.ensureInstalled(shell, shell, CONTAINER, locks, null));
  }

  @Test
  void rejectsInvalidContainerName() {
    var shell = new ScriptedShellExecutor();

    assertThrows(
        Exception.class,
        () -> ContainerSailSetup.ensureInstalled(shell, shell, "../bad", locks, null));
  }

  @Test
  void aDryRunReconcilesUnderNoLock() throws Exception {
    var probe = new ScriptedShellExecutor(OK).onFail(PROBE, "stale");

    var result =
        ContainerSailSetup.ensureInstalled(probe, new ShellExecutor(true), CONTAINER, locks, null);

    assertEquals(ContainerSailSetup.Result.UPDATED, result);
    try (var held = Files.list(locks)) {
      assertEquals(List.of(), held.toList(), "nothing changes, so nothing is held");
    }
  }

  @Test
  void twoReconcilesOfOneContainerTakeTurnsAndNeitherFails() throws Exception {
    var threads = new ArrayList<Thread>();
    var incus =
        new SharedIncus(
            new ScriptedShellExecutor(OK),
            () ->
                SharedIncus.awaitUntil(
                    () -> otherThan(threads).allMatch(SharedIncus.parkedOrDone())),
            CONTAINER);
    var first =
        new FutureTask<>(
            () -> ContainerSailSetup.ensureInstalled(incus, incus, CONTAINER, locks, null));
    var second =
        new FutureTask<>(
            () -> ContainerSailSetup.ensureInstalled(incus, incus, CONTAINER, locks, null));
    threads.addAll(List.of(new Thread(first), new Thread(second)));

    threads.forEach(Thread::start);

    assertEquals(
        Set.of(ContainerSailSetup.Result.UPDATED, ContainerSailSetup.Result.ALREADY_PRESENT),
        Set.of(first.get(), second.get()));
    assertEquals(List.of("sshd " + CONTAINER), incus.writes());
    assertEquals(
        1, incus.stampWrites(), "the helpers are written by the call that found them stale");
  }

  @Test
  void anApplyReachingTheMachineryWhileTheSweepHoldsItWaitsThenFindsItCurrent() throws Exception {
    var sweepInside = new CountDownLatch(1);
    var applying = new AtomicReference<Thread>();
    var incus =
        new SharedIncus(
            new ScriptedShellExecutor(OK),
            () -> {
              sweepInside.countDown();
              SharedIncus.awaitUntil(
                  () -> applying.get() != null && SharedIncus.parkedOrDone().test(applying.get()));
            },
            CONTAINER);
    var sweep = new FutureTask<>(() -> ContainerSetupSweep.reconcile(incus, CONTAINER, locks));
    var apply =
        new FutureTask<>(
            () -> ContainerSailSetup.ensureInstalled(incus, incus, CONTAINER, locks, null));

    new Thread(sweep).start();
    assertTrue(sweepInside.await(10, TimeUnit.SECONDS), "the sweep never reached the container");
    applying.set(new Thread(apply));
    applying.get().start();

    assertTrue(sweep.get(), "the sweep reconciled the container");
    assertEquals(ContainerSailSetup.Result.ALREADY_PRESENT, apply.get());
  }

  @Test
  void differentContainersReconcileAtOnce() throws Exception {
    var threads = new ArrayList<Thread>();
    var incus =
        new SharedIncus(
            new ScriptedShellExecutor(OK),
            () ->
                SharedIncus.awaitUntil(
                    () ->
                        otherThan(threads)
                            .allMatch(thread -> thread.getState() == Thread.State.TERMINATED)),
            "acme",
            "beta");
    var acme =
        new FutureTask<>(
            () -> ContainerSailSetup.ensureInstalled(incus, incus, "acme", locks, null));
    var beta =
        new FutureTask<>(
            () -> ContainerSailSetup.ensureInstalled(incus, incus, "beta", locks, null));
    threads.addAll(List.of(new Thread(acme), new Thread(beta)));

    threads.forEach(Thread::start);

    assertEquals(ContainerSailSetup.Result.UPDATED, acme.get());
    assertEquals(ContainerSailSetup.Result.UPDATED, beta.get());
  }

  private static Stream<Thread> otherThan(List<Thread> threads) {
    return threads.stream().filter(thread -> thread != Thread.currentThread());
  }
}
