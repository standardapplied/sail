/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.PrivateDirectory;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeoutException;
import java.util.stream.Stream;

/**
 * Every {@code incus file} command Sail runs, a push or a pull, each of a whole file: a push writes
 * the file whole over what was there, a pull reads it whole ({@link #transfer}). Content is staged
 * to a host-side file in the box's own {@code 0700} staging directory beside its database ({@link
 * #staging}), pushed with the caller-supplied flags (mode, ownership), then deleted whether or not
 * the push succeeds; what a push killed midway leaves there is removed by {@link #removeStaged}.
 * Content may be a secret: a run's credential and its person's login. It reaches the command as
 * that file, never as an argument.
 */
public final class ContainerFilePush {

  /** What Incus's SFTP client says when the server it reached closed before answering it. */
  private static final String CLOSED_BEFORE_HANDSHAKE =
      "error receiving version packet from server";

  private static final String RAN_AGAIN =
      "  [file] Incus closed its idle SFTP server as the transfer reached it; running it once more: ";

  private static final String WHERE_ITS_REASON_IS =
      "Incus's SFTP server closed again before the transfer began; why is in: journalctl -u incus"
          + " --grep 'SFTP server stopped with error'";

  private ContainerFilePush() {}

  /**
   * The directory content is staged in on its way into a container ({@link SailPaths#stagingDir}),
   * this account's alone ({@link PrivateDirectory}).
   */
  static Path staging() throws IOException {
    return staging(SailPaths.stagingDir());
  }

  static Path staging(Path dir) throws IOException {
    Files.createDirectories(dir.getParent());
    try {
      return PrivateDirectory.ensure(dir);
    } catch (UncheckedIOException refused) {
      throw refused.getCause();
    }
  }

  /**
   * Removes from the staging directory every file older than {@code age}: what a push killed before
   * its own delete left. Returns how many it removed; best-effort, so a directory that cannot be
   * tidied now is said and tried again by the next caller.
   */
  public static int removeStaged(Duration age) {
    try {
      return removeStaged(staging(), age);
    } catch (IOException e) {
      System.err.println("  [push] could not tidy the staging directory: " + e.getMessage());
      return 0;
    }
  }

  static int removeStaged(Path dir, Duration age) throws IOException {
    var before = Instant.now().minus(age);
    var removed = 0;
    try (Stream<Path> staged = Files.list(dir)) {
      for (var file : staged.toList()) {
        if (Files.getLastModifiedTime(file, LinkOption.NOFOLLOW_LINKS).toInstant().isBefore(before)
            && Files.deleteIfExists(file)) {
          removed++;
        }
      }
    }
    return removed;
  }

  /**
   * Pushes {@code content} to {@code remotePath} inside {@code containerName}. The {@code flags}
   * are inserted between {@code incus file push} and the source/destination arguments — e.g. {@code
   * List.of("--mode", "0600")} or {@code List.of("--uid", "1000", "--gid", "1000")}.
   */
  public static void push(
      ShellExec shell, String containerName, String remotePath, String content, List<String> flags)
      throws IOException, InterruptedException, TimeoutException {
    var tmpFile = Files.createTempFile(staging(), "push-", ".tmp");
    try {
      Files.writeString(tmpFile, content);
      push(shell, containerName, remotePath, tmpFile, flags);
    } finally {
      Files.deleteIfExists(tmpFile);
    }
  }

  /**
   * Pushes {@code content} to {@code remotePath} inside {@code containerName} as the dev user's
   * file, of {@code mode} when one is given ({@code 0600} for a secret), its directory made first
   * as the dev user: the one way Sail hands the dev user a file it wrote, a credential included.
   */
  public static void pushAsDev(
      ShellExec shell, String containerName, String remotePath, String content, String mode)
      throws IOException, InterruptedException, TimeoutException {
    var parentDir = remotePath.substring(0, remotePath.lastIndexOf('/'));
    shell.exec(ContainerExec.asDevUser(containerName, List.of("mkdir", "-p", parentDir)));
    var flags =
        new ArrayList<>(List.of("--uid", ContainerExec.DEV_UID, "--gid", ContainerExec.DEV_GID));
    if (mode != null) {
      flags.addAll(List.of("--mode", mode));
    }
    push(shell, containerName, remotePath, content, flags);
  }

  /**
   * Pushes the host file {@code source} to {@code remotePath} inside {@code containerName}, with
   * {@code flags} as above. The source is the caller's: it is read, never deleted.
   */
  public static void push(
      ShellExec shell, String containerName, String remotePath, Path source, List<String> flags)
      throws IOException, InterruptedException, TimeoutException {
    var cmd = new ArrayList<>(List.of("incus", "file", "push"));
    cmd.addAll(flags);
    cmd.add(source.toString());
    cmd.add(containerName + remotePath);
    var result = transfer(shell, containerName + remotePath, cmd);
    if (!result.ok()) {
      throw new IOException("Failed to push file to " + remotePath + ": " + result.stderr());
    }
  }

  /**
   * Pushes each of a project's shared files to its path under {@code workspace} inside {@code
   * containerName}, as the dev user's, of the mode it has on the host, making its directories.
   */
  public static void pushWorkspaceFiles(
      ShellExec shell, String containerName, String workspace, List<WorkspaceFiles.FileEntry> files)
      throws IOException, InterruptedException, TimeoutException {
    for (var file : files) {
      var mode = String.format("%04o", WorkspaceFiles.mode(file.hostPath()));
      push(
          shell,
          containerName,
          workspace + file.relativePath(),
          file.hostPath(),
          List.of(
              "-p",
              "--uid",
              ContainerExec.DEV_UID,
              "--gid",
              ContainerExec.DEV_GID,
              "--mode",
              mode));
    }
  }

  /**
   * Reads {@code remotePath} inside {@code containerName}, running or stopped: its content is the
   * result's stdout; a failed read is the caller's to tell (a file that is not there from one that
   * cannot be read).
   */
  public static ShellExec.Result pull(ShellExec shell, String containerName, String remotePath)
      throws IOException, InterruptedException, TimeoutException {
    var target = containerName + remotePath;
    return transfer(shell, target, List.of("incus", "file", "pull", target, "-"));
  }

  /**
   * Runs {@code command}, and runs it once more, identically, when Incus closed its SFTP server as
   * the command reached it, saying so with its {@code target} (an instance and a path, never
   * content), since a server's journal holds the lines of many instances: the one re-run Sail makes
   * of an Incus command, which this transfer earns on two counts.
   *
   * <p>The close is transient by design. Incus serves file transfers through one {@code forkfile}
   * SFTP server per instance, which exits by itself after 15 s with no transaction ({@code
   * cmd/incusd/main_forkfile.go} v7.7.0 lines 177-200: a 10 s tick, a 5 s grace, then {@code
   * os.Exit(0)}), and nothing stops new connections first. incusd keeps its own copy of the
   * listening socket and closes it only once it has reaped that process ({@code
   * internal/server/instance/drivers/driver_lxc.go} lines 8267-8279: the deferred {@code
   * forkfileListener.Close()} after {@code forkfile.Wait()}), while a new transfer dials whatever
   * socket is there (lines 8097-8100, "Found an existing server"). A dial in the few milliseconds
   * between is queued, never served, and reset only when incusd's last copy of the listening socket
   * closes: the dup handed to forkfile, whose deferred close (line 8184) runs after the deferred
   * removal of the socket file (lines 8267-8272), deferred calls running last first. The client
   * sees the reset only once the socket file is gone, so the identical command run at once finds no
   * server, and incusd spawns a fresh one under its spawn lock (line 8069), which cannot idle-exit
   * for 15 s: nothing is waited for, since there is nothing left to wait out.
   *
   * <p>The command is idempotent and had not begun. The client says {@link
   * #CLOSED_BEFORE_HANDSHAKE} only when the server's first answer, its version, never came ({@code
   * github.com/pkg/sftp} v1.13.13 {@code client.go} lines 305-307, in {@code NewClientPipe}),
   * before any request was sent, so nothing in the container changed; and every transfer here is
   * the whole file written over or read.
   *
   * <p>Any other failure is not that race, nor is a second such close: a server that cannot start
   * at all closes every connection this way. That one is answered with {@link #WHERE_ITS_REASON_IS}
   * after Incus's words, where incusd logs why.
   */
  private static ShellExec.Result transfer(ShellExec shell, String target, List<String> command)
      throws IOException, InterruptedException, TimeoutException {
    var result = shell.exec(command);
    if (!closedBeforeHandshake(result)) {
      return result;
    }
    System.err.println(RAN_AGAIN + target);
    var again = shell.exec(command);
    if (!closedBeforeHandshake(again)) {
      return again;
    }
    return new ShellExec.Result(
        again.exitCode(), again.stdout(), again.stderr().strip() + "\n" + WHERE_ITS_REASON_IS);
  }

  private static boolean closedBeforeHandshake(ShellExec.Result result) {
    return !result.ok() && result.stderr().contains(CLOSED_BEFORE_HANDSHAKE);
  }
}
