/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ContainerSailBinaryTest {

  @TempDir Path tempDir;

  private static final String CONTAINER = "acme-ws";
  private static final ShellExec.Result OK = new ShellExec.Result(0, "", "");

  @Test
  void missingNonExecutableOrNonElfHostBinaryIsZeroCostNoOp() throws Exception {
    var shell = new ScriptedShellExecutor(OK);

    assertEquals(
        ContainerBinarySync.Result.NOT_INSTALLED_ON_HOST,
        ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, null));
    assertEquals(
        ContainerBinarySync.Result.NOT_INSTALLED_ON_HOST,
        ContainerSailBinary.syncIfPresent(
            shell, shell, CONTAINER, tempDir.resolve("does-not-exist")));

    var nonExec =
        Files.writeString(tempDir.resolve("plain"), "\u007fELF-not-exec", StandardCharsets.UTF_8);
    nonExec.toFile().setExecutable(false);
    assertEquals(
        ContainerBinarySync.Result.NOT_INSTALLED_ON_HOST,
        ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, nonExec));

    var macho =
        Files.write(
            tempDir.resolve("macho-bin"),
            new byte[] {(byte) 0xCF, (byte) 0xFA, (byte) 0xED, (byte) 0xFE, 0x01});
    assertTrue(macho.toFile().setExecutable(true));
    assertEquals(
        ContainerBinarySync.Result.NOT_INSTALLED_ON_HOST,
        ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, macho));

    assertTrue(shell.invocations().isEmpty(), "absent or non-ELF binary must run zero commands");
  }

  @Test
  void alreadyCurrentContainerCostsOnlyOneProbe() throws Exception {
    var bin = fakeSailBinary("v1-sail");
    var sha = ContainerBinarySync.sha256Cached(bin);
    var probe = new ScriptedShellExecutor(OK).onOk(ContainerSailBinary.STAMP_PATH);
    var mutator = new ScriptedShellExecutor(OK);

    var result = ContainerSailBinary.syncIfPresent(probe, mutator, CONTAINER, bin);

    assertEquals(ContainerBinarySync.Result.ALREADY_PRESENT, result);
    assertEquals(1, probe.invocations().size());
    assertTrue(probe.invocations().getFirst().contains(sha));
    assertTrue(probe.invocations().getFirst().contains(ContainerSailBinary.CONTAINER_BINARY_PATH));
    assertTrue(mutator.invocations().isEmpty());
  }

  @Test
  void staleOrMissingBinaryIsPushedAtomicallyAndStamped() throws Exception {
    var bin = fakeSailBinary("v1-sail");
    var sha = ContainerBinarySync.sha256Cached(bin);
    var probe = new ScriptedShellExecutor(OK).onFail(ContainerSailBinary.STAMP_PATH, "missing");
    var mutator = new ScriptedShellExecutor(OK);

    var result = ContainerSailBinary.syncIfPresent(probe, mutator, CONTAINER, bin);

    assertEquals(ContainerBinarySync.Result.UPDATED, result);
    assertTrue(
        mutator.invocations().stream()
            .anyMatch(
                cmd ->
                    cmd.contains("incus file push")
                        && cmd.contains("--mode 0755")
                        && cmd.contains(
                            CONTAINER + ContainerSailBinary.CONTAINER_BINARY_PATH + ".sail-new.")),
        "must push uniquely-named staged binary as executable 0755: " + mutator.invocations());
    assertTrue(
        mutator.invocations().stream()
            .anyMatch(
                cmd ->
                    cmd.contains("mv -f -- ")
                        && cmd.contains(ContainerSailBinary.CONTAINER_BINARY_PATH + ".sail-new.")
                        && cmd.endsWith(" " + ContainerSailBinary.CONTAINER_BINARY_PATH)),
        "must atomically move staged binary into place: " + mutator.invocations());
    assertTrue(
        mutator.invocations().stream()
            .anyMatch(
                cmd -> cmd.contains(sha) && cmd.endsWith(" " + ContainerSailBinary.STAMP_PATH)),
        "must stamp the binary SHA-256: " + mutator.invocations());
  }

  @Test
  void failedMoveCleansUpStagedBinaryAndThrows() throws Exception {
    var bin = fakeSailBinary("v1-sail");
    var shell =
        new ScriptedShellExecutor(OK)
            .onFail(ContainerSailBinary.STAMP_PATH, "missing")
            .onFail("mv -f --", "read-only filesystem");

    assertThrows(
        IOException.class, () -> ContainerSailBinary.syncIfPresent(shell, shell, CONTAINER, bin));
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                cmd ->
                    cmd.contains("rm -f -- ")
                        && cmd.contains(ContainerSailBinary.CONTAINER_BINARY_PATH + ".sail-new.")));

    var pushFailShell =
        new ScriptedShellExecutor(OK)
            .onFail("cat --", "missing")
            .onFail("incus file push", "disk full");
    assertThrows(
        IOException.class,
        () -> ContainerSailBinary.syncIfPresent(pushFailShell, pushFailShell, CONTAINER, bin));
    assertTrue(
        pushFailShell.invocations().stream()
            .anyMatch(
                cmd ->
                    cmd.contains("rm -f -- ")
                        && cmd.contains(ContainerSailBinary.CONTAINER_BINARY_PATH + ".sail-new.")),
        "failed push must also clean up staged temp file");
  }

  @Test
  void ensureAvailableForCompanySkillSyncsWhenHostBinaryPresentAndChecksTestXOtherwise()
      throws Exception {
    var bin = fakeSailBinary("v1-sail");
    var syncShell = new ScriptedShellExecutor(OK).onFail("cat --", "missing");
    assertTrue(ContainerSailBinary.ensureAvailableForCompanySkill(syncShell, CONTAINER, bin));
    assertTrue(syncShell.invocations().stream().anyMatch(c -> c.contains("incus file push")));

    var presentInContainer = new ScriptedShellExecutor(OK).onOk("test -x /usr/local/bin/sail");
    assertTrue(
        ContainerSailBinary.ensureAvailableForCompanySkill(presentInContainer, CONTAINER, null));
    assertEquals(1, presentInContainer.invocations().size());

    var missingInContainer =
        new ScriptedShellExecutor(OK).onFail("test -x /usr/local/bin/sail", "");
    assertFalse(
        ContainerSailBinary.ensureAvailableForCompanySkill(missingInContainer, CONTAINER, null));
  }

  @Test
  void containerSailSetupReturnsUpdatedWhenMachineryCurrentButSailBinarySynced() throws Exception {
    var sailBin = fakeSailBinary("v1-sail");
    var locks = tempDir.resolve("locks");
    var probe =
        new ScriptedShellExecutor(OK)
            .onOk("cmp -s --")
            .onFail(ContainerSailBinary.STAMP_PATH, "missing");
    var mutator = new ScriptedShellExecutor(OK);

    var result =
        ContainerSailSetup.ensureInstalled(probe, mutator, CONTAINER, locks, null, sailBin);

    assertEquals(ContainerSailSetup.Result.UPDATED, result);
    assertTrue(
        mutator.invocations().stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains(CONTAINER + "/usr/local/bin/sail.sail-new.")));
  }

  private Path fakeSailBinary(String contents) throws IOException {
    var file =
        Files.writeString(tempDir.resolve("sail"), "\u007fELF" + contents, StandardCharsets.UTF_8);
    assertTrue(file.toFile().setExecutable(true));
    return file;
  }
}
