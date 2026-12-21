/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.time.Instant;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ContainerOfficeBinaryTest {

  @TempDir Path tempDir;

  private static final String CONTAINER = "acme-ws";
  private static final ShellExec.Result OK = new ShellExec.Result(0, "", "");

  @Test
  void missingNonExecutableOrNonElfHostBinaryIsZeroCostNoOp() throws Exception {
    var shell = new ScriptedShellExecutor(OK);

    assertEquals(
        ContainerOfficeBinary.Result.NOT_INSTALLED_ON_HOST,
        ContainerOfficeBinary.syncIfPresent(shell, shell, CONTAINER, null));
    assertEquals(
        ContainerOfficeBinary.Result.NOT_INSTALLED_ON_HOST,
        ContainerOfficeBinary.syncIfPresent(
            shell, shell, CONTAINER, tempDir.resolve("does-not-exist")));

    var nonExec =
        Files.writeString(tempDir.resolve("plain"), "\u007fELF-not-exec", StandardCharsets.UTF_8);
    nonExec.toFile().setExecutable(false);
    assertEquals(
        ContainerOfficeBinary.Result.NOT_INSTALLED_ON_HOST,
        ContainerOfficeBinary.syncIfPresent(shell, shell, CONTAINER, nonExec));

    var macho =
        Files.write(
            tempDir.resolve("macho-bin"),
            new byte[] {(byte) 0xCF, (byte) 0xFA, (byte) 0xED, (byte) 0xFE, 0x01});
    assertTrue(macho.toFile().setExecutable(true));
    assertEquals(
        ContainerOfficeBinary.Result.NOT_INSTALLED_ON_HOST,
        ContainerOfficeBinary.syncIfPresent(shell, shell, CONTAINER, macho));

    assertTrue(shell.invocations().isEmpty(), "absent or non-ELF binary must run zero commands");
  }

  @Test
  void alreadyCurrentContainerCostsOnlyOneProbe() throws Exception {
    var bin = fakeOfficeBinary("v1-binary");
    var sha = ContainerOfficeBinary.sha256Cached(bin);
    var probe = new ScriptedShellExecutor(OK).onOk(ContainerOfficeBinary.STAMP_PATH);
    var mutator = new ScriptedShellExecutor(OK);

    var result = ContainerOfficeBinary.syncIfPresent(probe, mutator, CONTAINER, bin);

    assertEquals(ContainerOfficeBinary.Result.ALREADY_PRESENT, result);
    assertEquals(1, probe.invocations().size());
    assertTrue(probe.invocations().getFirst().contains(sha));
    assertTrue(
        probe.invocations().getFirst().contains(ContainerOfficeBinary.CONTAINER_BINARY_PATH));
    assertTrue(mutator.invocations().isEmpty());
  }

  @Test
  void staleOrMissingBinaryInContainerIsPushedAndStamped() throws Exception {
    var bin = fakeOfficeBinary("v1-binary");
    var sha = ContainerOfficeBinary.sha256Cached(bin);
    var probe = new ScriptedShellExecutor(OK).onFail(ContainerOfficeBinary.STAMP_PATH, "missing");
    var mutator = new ScriptedShellExecutor(OK);

    var result = ContainerOfficeBinary.syncIfPresent(probe, mutator, CONTAINER, bin);

    assertEquals(ContainerOfficeBinary.Result.UPDATED, result);
    assertEquals(1, probe.invocations().size());
    assertTrue(
        mutator.invocations().stream()
            .anyMatch(
                cmd ->
                    cmd.contains("incus file push")
                        && cmd.contains("--mode 0755")
                        && cmd.contains(CONTAINER + ContainerOfficeBinary.CONTAINER_BINARY_PATH)),
        "must push binary as executable 0755: " + mutator.invocations());
    assertTrue(
        mutator.invocations().stream()
            .anyMatch(
                cmd -> cmd.contains(sha) && cmd.endsWith(" " + ContainerOfficeBinary.STAMP_PATH)),
        "must stamp the binary SHA-256: " + mutator.invocations());
  }

  @Test
  void hashCacheRefreshesWhenHostBinaryChanges() throws Exception {
    var bin = fakeOfficeBinary("v1-payload");
    var hash1 = ContainerOfficeBinary.sha256Cached(bin);

    Files.writeString(bin, "\u007fELF-v2-payload-longer", StandardCharsets.UTF_8);
    Files.setLastModifiedTime(bin, FileTime.from(Instant.now().plusSeconds(5)));
    var hash2 = ContainerOfficeBinary.sha256Cached(bin);

    assertNotEquals(hash1, hash2);
  }

  @Test
  void failedPushPropagatesLoudly() throws Exception {
    var bin = fakeOfficeBinary("v1-binary");
    var shell =
        new ScriptedShellExecutor(OK)
            .onFail(ContainerOfficeBinary.STAMP_PATH, "missing")
            .onFail("incus file push", "disk full");

    assertThrows(
        IOException.class, () -> ContainerOfficeBinary.syncIfPresent(shell, shell, CONTAINER, bin));
  }

  @Test
  void containerSailSetupReturnsUpdatedWhenMachineryCurrentButOfficeBinarySynced()
      throws Exception {
    var bin = fakeOfficeBinary("v1-binary");
    var locks = tempDir.resolve("locks");
    var probe =
        new ScriptedShellExecutor(OK)
            .onOk("cmp -s --")
            .onFail(ContainerOfficeBinary.STAMP_PATH, "missing");
    var mutator = new ScriptedShellExecutor(OK);

    var result = ContainerSailSetup.ensureInstalled(probe, mutator, CONTAINER, locks, bin);

    assertEquals(ContainerSailSetup.Result.UPDATED, result);
    assertTrue(
        mutator.invocations().stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains(CONTAINER + "/usr/local/bin/sail-office")));
  }

  private Path fakeOfficeBinary(String contents) throws IOException {
    var file =
        Files.writeString(
            tempDir.resolve("sail-office"), "\u007fELF" + contents, StandardCharsets.UTF_8);
    assertTrue(file.toFile().setExecutable(true));
    return file;
  }
}
