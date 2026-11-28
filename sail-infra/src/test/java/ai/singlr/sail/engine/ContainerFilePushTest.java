/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

@Timeout(60)
class ContainerFilePushTest {

  private static final String CLOSED_BEFORE_HANDSHAKE =
      "Error: error receiving version packet from server: server unexpectedly closed connection:"
          + " unexpected EOF\n";

  private static final String RAN_AGAIN =
      "  [file] Incus closed its idle SFTP server as the transfer reached it; running it once more:";

  private static final String WHERE_ITS_REASON_IS =
      "Incus's SFTP server closed again before the transfer began; why is in: journalctl -u incus"
          + " --grep 'SFTP server stopped with error'";

  private static final List<String> WORKSPACE_FLAGS =
      List.of("-p", "--uid", "1000", "--gid", "1000", "--mode", "0644");

  private final ByteArrayOutputStream said = new ByteArrayOutputStream();
  private PrintStream stderr;

  @BeforeEach
  void hearStderr() {
    stderr = System.err;
    System.setErr(new PrintStream(said, true, StandardCharsets.UTF_8));
  }

  @AfterEach
  void restoreStderr() {
    System.setErr(stderr);
  }

  private String said() {
    return said.toString(StandardCharsets.UTF_8);
  }

  private static Path stagedTempFile(String invocation) {
    return Arrays.stream(invocation.split(" "))
        .filter(token -> token.contains("/staging/push-"))
        .map(Path::of)
        .findFirst()
        .orElseThrow();
  }

  @Test
  void buildsIncusPushWithFlagsAndDestination() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus file push");
    ContainerFilePush.push(
        shell, "acme", "/etc/sail/project.yaml", "hi", List.of("--mode", "0600"));

    var push =
        shell.invocations().stream()
            .filter(c -> c.startsWith("incus file push"))
            .findFirst()
            .orElseThrow();
    assertTrue(push.contains("--mode 0600"), push);
    assertTrue(push.endsWith("acme/etc/sail/project.yaml"), push);
  }

  @Test
  void throwsWhenPushFailsIncludingPathAndStderr() {
    var shell = new ScriptedShellExecutor().onFail("incus file push", "boom");
    var ex =
        assertThrows(
            IOException.class,
            () -> ContainerFilePush.push(shell, "acme", "/tmp/x", "data", List.of()));
    assertTrue(ex.getMessage().contains("/tmp/x"));
    assertTrue(ex.getMessage().contains("boom"));
  }

  @Test
  void deletesStagedTempFileOnSuccess() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus file push");
    ContainerFilePush.push(shell, "acme", "/tmp/x", "data", List.of());

    var staged = stagedTempFile(shell.invocations().getFirst());
    assertFalse(Files.exists(staged), "Temp file should be deleted after a successful push");
  }

  @Test
  void pushesACallersFileAsItIsAndLeavesItWhereItWas(@TempDir Path dir) throws Exception {
    var source = Files.writeString(dir.resolve("check.sh"), "#!/bin/sh\ntrue\n");
    var shell = new ScriptedShellExecutor().onOk("incus file push");

    ContainerFilePush.push(
        shell,
        "acme",
        "/home/dev/.claude/skills/x/check.sh",
        source,
        List.of("--uid", "1000", "--gid", "1000", "--mode", "0755"));

    assertEquals(
        List.of(
            List.of(
                "incus",
                "file",
                "push",
                "--uid",
                "1000",
                "--gid",
                "1000",
                "--mode",
                "0755",
                source.toString(),
                "acme/home/dev/.claude/skills/x/check.sh")),
        shell.arguments());
    assertEquals("#!/bin/sh\ntrue\n", Files.readString(source), "the caller's file is its own");
  }

  @Test
  void aCallersFileThatCannotBePushedFailsNamingThePathAndIsLeftToo(@TempDir Path dir)
      throws Exception {
    var source = Files.writeString(dir.resolve("check.sh"), "true");
    var shell = new ScriptedShellExecutor().onFail("incus file push", "boom");

    var failed =
        assertThrows(
            IOException.class,
            () -> ContainerFilePush.push(shell, "acme", "/tmp/x", source, List.of()));

    assertEquals("Failed to push file to /tmp/x: boom", failed.getMessage());
    assertTrue(Files.exists(source));
  }

  @Test
  void deletesStagedTempFileOnFailure() {
    var shell = new ScriptedShellExecutor().onFail("incus file push", "boom");
    assertThrows(
        IOException.class,
        () -> ContainerFilePush.push(shell, "acme", "/tmp/x", "data", List.of()));

    var staged = stagedTempFile(shell.invocations().getFirst());
    assertFalse(Files.exists(staged), "Temp file should be deleted even when the push fails");
  }

  @Test
  void contentIsStagedOnlyInTheBoxsOwnPrivateDirectoryBesideItsDatabase() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus file push");
    ContainerFilePush.push(shell, "acme", "/tmp/x", "secret", List.of());

    var dir = stagedTempFile(shell.invocations().getFirst()).getParent();
    assertEquals(SailPaths.stagingDir(), dir);
    assertEquals(SailPaths.dataDir(), dir.getParent(), "never in the shared /tmp");
    assertEquals("rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(dir)));
  }

  @Test
  void aStagingDirectoryFoundReadableByOthersIsMadePrivateAgain(@TempDir Path tmp)
      throws Exception {
    var dir = ContainerFilePush.staging(tmp.resolve("staging"));
    Files.setPosixFilePermissions(dir, PosixFilePermissions.fromString("rwxr-xr-x"));

    ContainerFilePush.staging(tmp.resolve("staging"));

    assertEquals("rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(dir)));
  }

  @Test
  void aStagingDirectoryThatIsALinkIsRefused(@TempDir Path tmp) throws Exception {
    var elsewhere = Files.createDirectory(tmp.resolve("elsewhere"));
    Files.createSymbolicLink(tmp.resolve("staging"), elsewhere);

    assertThrows(IOException.class, () -> ContainerFilePush.staging(tmp.resolve("staging")));
  }

  @Test
  void whatAKilledPushLeftIsRemovedOnceItIsOldAndAPushInFlightIsKept(@TempDir Path tmp)
      throws Exception {
    var dir = ContainerFilePush.staging(tmp.resolve("staging"));
    var left = Files.writeString(dir.resolve("push-left.tmp"), "secret");
    Files.setLastModifiedTime(left, FileTime.from(Instant.now().minus(Duration.ofMinutes(5))));
    var inFlight = Files.writeString(dir.resolve("push-now.tmp"), "secret");

    assertEquals(1, ContainerFilePush.removeStaged(dir, Duration.ofMinutes(1)));

    assertFalse(Files.exists(left));
    assertTrue(Files.exists(inFlight));
  }

  @Test
  void aPushWhoseSftpServerClosedBeforeItsHandshakeRunsOnceMoreAsItWasAndWritesTheWholeFile()
      throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onceOnFail("incus file push", CLOSED_BEFORE_HANDSHAKE)
            .onOk("incus file");

    ContainerFilePush.push(
        shell, "acme", "/home/dev/workspace/notes.md", "Notes.", WORKSPACE_FLAGS);

    var first = shell.arguments().getFirst();
    assertEquals(
        Stream.of(
                List.of("incus", "file", "push"),
                WORKSPACE_FLAGS,
                List.of(stagedTempFile(String.join(" ", first)).toString()),
                List.of("acme/home/dev/workspace/notes.md"))
            .flatMap(List::stream)
            .toList(),
        first);
    assertEquals(List.of(first, first), shell.arguments(), "the identical command, twice");
    assertEquals(List.of("Notes.", "Notes."), shell.pushed(), "the whole file each time");
    assertEquals(RAN_AGAIN + " acme/home/dev/workspace/notes.md\n", said());
  }

  @Test
  void aPushThatFailsAnyOtherWayRunsOnceAndFailsInIncussWords() {
    var shell =
        new ScriptedShellExecutor()
            .onceOnFail("incus file push", "Error: I/O\n")
            .onOk("incus file");

    var failed =
        assertThrows(
            IOException.class,
            () -> ContainerFilePush.push(shell, "acme", "/tmp/x", "data", List.of()));

    assertEquals("Failed to push file to /tmp/x: Error: I/O\n", failed.getMessage());
    assertEquals(1, shell.invocations().size());
    assertEquals("", said());
  }

  @Test
  void aPushWhoseSftpServerClosesTwiceRunsTwiceAndFailsSayingWhereIncusLoggedWhy() {
    var shell =
        new ScriptedShellExecutor()
            .onceOnFail(
                "incus file push", "Error: error receiving version packet from server: EOF\n")
            .onFail("incus file", CLOSED_BEFORE_HANDSHAKE);

    var failed =
        assertThrows(
            IOException.class,
            () -> ContainerFilePush.push(shell, "acme", "/tmp/x", "data", List.of()));

    assertEquals(
        "Failed to push file to /tmp/x: "
            + CLOSED_BEFORE_HANDSHAKE.strip()
            + "\n"
            + WHERE_ITS_REASON_IS,
        failed.getMessage());
    assertEquals(2, shell.invocations().size());
    assertEquals(RAN_AGAIN + " acme/tmp/x\n", said());
  }

  @Test
  void aSecretPushedTwiceReachesNoArgumentNoErrorAndNoLine() {
    var secret = "https://ada:s3cret-login@forge.test";
    var shell = new ScriptedShellExecutor().onFail("incus file push", CLOSED_BEFORE_HANDSHAKE);

    var failed =
        assertThrows(
            IOException.class,
            () ->
                ContainerFilePush.pushAsDev(
                    shell, "acme", "/home/dev/.git-credentials", secret, "0600"));

    assertEquals(List.of(secret, secret), shell.pushed(), "staged in a file both times");
    assertTrue(shell.invocations().stream().noneMatch(c -> c.contains("s3cret")));
    assertFalse(failed.getMessage().contains("s3cret"), failed.getMessage());
    assertEquals(RAN_AGAIN + " acme/home/dev/.git-credentials\n", said(), "the target, no content");
  }

  @Test
  void aPullWhoseSftpServerClosedBeforeItsHandshakeRunsOnceMoreAndAnswersWhatTheSecondRead()
      throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onceOnFail("incus file pull", CLOSED_BEFORE_HANDSHAKE)
            .onOk("incus file", "dev:x:1000:1000::/home/dev:/bin/bash\n");

    var pulled = ContainerFilePush.pull(shell, "acme", "/etc/passwd");

    assertEquals(new ShellExec.Result(0, "dev:x:1000:1000::/home/dev:/bin/bash\n", ""), pulled);
    var read = List.of("incus", "file", "pull", "acme/etc/passwd", "-");
    assertEquals(List.of(read, read), shell.arguments());
    assertEquals(RAN_AGAIN + " acme/etc/passwd\n", said());
  }

  @Test
  void aPullThatFailsAnyOtherWayRunsOnceAndAnswersIncussWords() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onceOnFail("incus file pull", "Error: Not Found\n")
            .onOk("incus file", "found");

    var pulled = ContainerFilePush.pull(shell, "acme", "/home/dev/.ssh/authorized_keys");

    assertEquals(new ShellExec.Result(1, "", "Error: Not Found\n"), pulled);
    assertEquals(1, shell.invocations().size());
    assertEquals("", said());
  }

  @Test
  void aPullWhoseSftpServerClosesTwiceRunsTwiceAndAnswersWhereIncusLoggedWhy() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onceOnFail("incus file pull", "Error: error receiving version packet from server\n")
            .onFail("incus file", CLOSED_BEFORE_HANDSHAKE);

    var pulled = ContainerFilePush.pull(shell, "acme", "/etc/passwd");

    assertEquals(
        new ShellExec.Result(1, "", CLOSED_BEFORE_HANDSHAKE.strip() + "\n" + WHERE_ITS_REASON_IS),
        pulled);
    assertEquals(2, shell.invocations().size());
    assertEquals(RAN_AGAIN + " acme/etc/passwd\n", said());
  }
}
