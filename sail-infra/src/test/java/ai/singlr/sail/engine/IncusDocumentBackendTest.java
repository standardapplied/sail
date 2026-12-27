/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class IncusDocumentBackendTest {

  private static final String BLOB_OID = "0123456789abcdef0123456789abcdef01234567";

  @TempDir Path tempDir;

  @Test
  void parsesListeningPortsExcludingPrivilegedAndEphemeral() {
    var stdout =
        """
        LISTEN 0 511 127.0.0.1:3000 0.0.0.0:* users:(("node",pid=12,fd=20))
        LISTEN 0 511 [::1]:3000 [::]:*
        LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=1,fd=3))
        LISTEN 0 128 127.0.0.53%lo:53 0.0.0.0:* users:(("systemd-resolve",pid=2,fd=4))
        LISTEN 0 128 127.0.0.1:2375 0.0.0.0:* users:(("dockerd",pid=3,fd=5))
        LISTEN 0 128 127.0.0.1:60123 0.0.0.0:* users:(("ephemeral",pid=4,fd=6))
        LISTEN 0 128 *:5173 *:* users:(("vite",pid=9,fd=7))
        LISTEN 0 128 0.0.0.0:80 0.0.0.0:*
        """;

    assertEquals(
        List.of(
            new DocumentBackend.ListeningPort(80, null),
            new DocumentBackend.ListeningPort(3000, "node"),
            new DocumentBackend.ListeningPort(5173, "vite")),
        WorkspaceParsers.parseListeningPorts(stdout));
  }

  @Test
  void listsListeningPortsAndWorkspaceFilesPreservingLeadingSpacesAndCappingCount()
      throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk(
                "ss -ltnpH",
                "LISTEN 0 128 127.0.0.1:8080 0.0.0.0:* users:((\"java\",pid=5,fd=9))\n")
            .onOk(
                "find /home/dev/workspace",
                " spaced.md\t10\t1700000000.5\na.java\t25\t1700000001.0\nc.txt\t5\t1700000002.0\n");
    var backend = new IncusDocumentBackend(shell);

    assertEquals(
        List.of(new DocumentBackend.ListeningPort(8080, "java")),
        backend.listListeningPorts("acme-ws"));
    assertEquals(
        List.of(
            new DocumentBackend.WorkspaceFile(" spaced.md", 10, Instant.ofEpochSecond(1700000000L)),
            new DocumentBackend.WorkspaceFile("a.java", 25, Instant.ofEpochSecond(1700000001L))),
        backend.listWorkspaceFiles("acme-ws", 6, 2));
  }

  @Test
  void readCurrentFileScriptRejectsSymlinksParentSymlinksDirectoriesAndOversizedFiles()
      throws Exception {
    var workspace = Files.createDirectories(tempDir.resolve("workspace"));
    var outside = tempDir.resolve("secret.txt");
    Files.writeString(outside, "top-secret");
    Files.writeString(workspace.resolve("doc.md"), "hello-doc\n");
    Files.writeString(workspace.resolve("big.bin"), "x".repeat(200));
    Files.createDirectories(workspace.resolve("sub"));
    Files.createSymbolicLink(workspace.resolve("link.md"), outside);
    Files.createSymbolicLink(workspace.resolve("escape"), tempDir);

    ShellExec localPython =
        new ShellExec() {
          @Override
          public Result exec(List<String> cmd) {
            return new Result(1, "", "unexpected");
          }

          @Override
          public Result exec(List<String> cmd, Path workDir, Duration timeout) {
            return new Result(1, "", "unexpected");
          }

          @Override
          public InputStream stream(List<String> cmd) throws IOException {
            var sep = cmd.indexOf("--");
            var inner = cmd.subList(sep + 1, cmd.size());
            var rel = inner.get(5);
            var limit = inner.get(6);
            var proc =
                new ProcessBuilder(
                        "python3",
                        "-I",
                        "-c",
                        IncusDocumentBackend.READ_CURRENT_SCRIPT,
                        workspace.toString(),
                        rel,
                        limit)
                    .redirectInput(ShellExecutor.NO_INPUT)
                    .redirectError(ProcessBuilder.Redirect.DISCARD)
                    .start();
            try (var in = proc.getInputStream()) {
              var bytes = in.readAllBytes();
              proc.waitFor();
              return new ByteArrayInputStream(bytes);
            } catch (InterruptedException e) {
              Thread.currentThread().interrupt();
              throw new IOException(e);
            } finally {
              proc.destroyForcibly();
            }
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var backend = new IncusDocumentBackend(localPython);

    var ok =
        assertInstanceOf(
            DocumentBackend.FileRead.Present.class,
            backend.readCurrentFile("acme-ws", "doc.md", 64));
    assertArrayEquals("hello-doc\n".getBytes(StandardCharsets.UTF_8), ok.bytes());
    assertInstanceOf(
        DocumentBackend.FileRead.Missing.class,
        backend.readCurrentFile("acme-ws", "missing.md", 64));
    assertInstanceOf(
        DocumentBackend.FileRead.TooLarge.class, backend.readCurrentFile("acme-ws", "big.bin", 64));
    assertThrows(
        IllegalArgumentException.class, () -> backend.readCurrentFile("acme-ws", "link.md", 64));
    assertThrows(
        IllegalArgumentException.class,
        () -> backend.readCurrentFile("acme-ws", "escape/secret.txt", 64));
    assertThrows(
        IllegalArgumentException.class, () -> backend.readCurrentFile("acme-ws", "sub", 64));
  }

  @Test
  void readsGitHeadFilesWithSymlinkAndStreamingCaps() throws Exception {
    var payload = "hello-doc\n".getBytes(StandardCharsets.UTF_8);
    ShellExec shell =
        new ShellExec() {
          @Override
          public Result exec(List<String> cmd) {
            if (cmd.contains("ls-tree")) {
              var path = cmd.getLast();
              if (path.equals("doc.md")) {
                return new Result(0, "100644 blob " + BLOB_OID + "\tdoc.md\n", "");
              }
              if (path.equals("link.md")) {
                return new Result(0, "120000 blob " + BLOB_OID + "\tlink.md\n", "");
              }
              if (path.equals("dir")) {
                return new Result(0, "040000 tree " + BLOB_OID + "\tdir\n", "");
              }
              return new Result(0, "", "");
            }
            if (cmd.contains("cat-file") && cmd.contains("-s")) {
              return new Result(0, payload.length + "\n", "");
            }
            if (cmd.contains("rev-parse")) {
              return new Result(0, "abc1234\n", "");
            }
            return new Result(1, "", "unexpected");
          }

          @Override
          public Result exec(List<String> cmd, Path workDir, Duration timeout) {
            return exec(cmd);
          }

          @Override
          public InputStream stream(List<String> cmd) throws IOException {
            if (cmd.contains("blob")) {
              return new ByteArrayInputStream(payload);
            }
            throw new IOException("unexpected stream");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var backend = new IncusDocumentBackend(shell);

    var head =
        assertInstanceOf(
            DocumentBackend.FileRead.Present.class,
            backend.readGitHeadFile("acme-ws", "doc.md", 64));
    assertArrayEquals(payload, head.bytes());
    assertThrows(
        IllegalArgumentException.class, () -> backend.readGitHeadFile("acme-ws", "link.md", 64));
    assertInstanceOf(
        DocumentBackend.FileRead.Missing.class, backend.readGitHeadFile("acme-ws", "dir", 64));
    assertInstanceOf(
        DocumentBackend.FileRead.Missing.class, backend.readGitHeadFile("acme-ws", "nope.md", 64));
    assertEquals(Optional.of("abc1234"), backend.gitHead("acme-ws"));
  }

  @Test
  void readsSnapshotFilesFromZfsAndDirPoolsWithSymlinkDirectoryAndSizeEnforcement()
      throws Exception {
    var pools = Files.createDirectories(tempDir.resolve("storage-pools"));
    var outside = tempDir.resolve("host-secret.txt");
    Files.writeString(outside, "do-not-read");

    var zfsWorkspace =
        Files.createDirectories(
            pools.resolve(
                "zfs-pool/containers/acme-ws/.zfs/snapshot/snapshot-cp-1/rootfs/home/dev/workspace"));
    Files.createDirectories(zfsWorkspace.resolve("nested"));
    Files.writeString(zfsWorkspace.resolve("nested/doc.md"), "from-zfs\n");
    Files.writeString(zfsWorkspace.resolve("big.bin"), "x".repeat(200));
    Files.createSymbolicLink(zfsWorkspace.resolve("leaf-link.md"), outside);
    Files.createSymbolicLink(zfsWorkspace.resolve("dir-link"), tempDir);

    var dirWorkspace =
        Files.createDirectories(
            pools.resolve("default/containers-snapshots/dir-ws/cp-2/rootfs/home/dev/workspace"));
    Files.writeString(dirWorkspace.resolve("note.md"), "from-dir\n");

    var shell =
        new ScriptedShellExecutor()
            .onOk("incus config device get acme-ws root pool", "zfs-pool\n")
            .onOk("incus config device get dir-ws root pool", "\n")
            .onOk("incus config device get evil-pool root pool", "../etc\n")
            .onFail("incus config device get broken-ws root pool", "instance not found");
    var backend = new IncusDocumentBackend(shell, pools);

    var zfsRead =
        assertInstanceOf(
            DocumentBackend.FileRead.Present.class,
            backend.readSnapshotFile("acme-ws", "cp-1", "nested/doc.md", 64));
    assertArrayEquals("from-zfs\n".getBytes(StandardCharsets.UTF_8), zfsRead.bytes());

    var dirRead =
        assertInstanceOf(
            DocumentBackend.FileRead.Present.class,
            backend.readSnapshotFile("dir-ws", "cp-2", "note.md", 64));
    assertArrayEquals("from-dir\n".getBytes(StandardCharsets.UTF_8), dirRead.bytes());

    assertInstanceOf(
        DocumentBackend.FileRead.Missing.class,
        backend.readSnapshotFile("acme-ws", "cp-1", "missing.md", 64));
    assertInstanceOf(
        DocumentBackend.FileRead.Missing.class,
        backend.readSnapshotFile("acme-ws", "cp-1", "nested/doc.md/child", 64));
    assertInstanceOf(
        DocumentBackend.FileRead.Missing.class,
        backend.readSnapshotFile("acme-ws", "cp-missing", "nested/doc.md", 64));
    assertInstanceOf(
        DocumentBackend.FileRead.TooLarge.class,
        backend.readSnapshotFile("acme-ws", "cp-1", "big.bin", 64));

    assertThrows(
        IllegalArgumentException.class,
        () -> backend.readSnapshotFile("acme-ws", "cp-1", "leaf-link.md", 64));
    assertThrows(
        IllegalArgumentException.class,
        () -> backend.readSnapshotFile("acme-ws", "cp-1", "dir-link/host-secret.txt", 64));
    assertThrows(
        IllegalArgumentException.class,
        () -> backend.readSnapshotFile("acme-ws", "cp-1", "nested", 64));
    assertThrows(
        IllegalArgumentException.class,
        () -> backend.readSnapshotFile("acme-ws", "../evil", "nested/doc.md", 64));
    assertThrows(
        IOException.class,
        () -> backend.readSnapshotFile("evil-pool", "cp-1", "nested/doc.md", 64));
    assertThrows(
        IOException.class,
        () -> backend.readSnapshotFile("broken-ws", "cp-1", "nested/doc.md", 64));

    var seamBackend = new IncusDocumentBackend(shell, (c, s) -> Optional.of(zfsWorkspace));
    var viaSeam =
        assertInstanceOf(
            DocumentBackend.FileRead.Present.class,
            seamBackend.readSnapshotFile("acme-ws", "cp-1", "nested/doc.md", 64));
    assertArrayEquals("from-zfs\n".getBytes(StandardCharsets.UTF_8), viaSeam.bytes());

    // Symlinked ancestor above workspaceRoot (e.g. macOS /var -> /private/var) still succeeds
    // while symlinks inside workspaceRoot remain rejected.
    var symlinkedPools = Files.createSymbolicLink(tempDir.resolve("pools-alias"), pools);
    var aliasedBackend = new IncusDocumentBackend(shell, symlinkedPools);
    var viaAlias =
        assertInstanceOf(
            DocumentBackend.FileRead.Present.class,
            aliasedBackend.readSnapshotFile("acme-ws", "cp-1", "nested/doc.md", 64));
    assertArrayEquals("from-zfs\n".getBytes(StandardCharsets.UTF_8), viaAlias.bytes());
    assertThrows(
        IllegalArgumentException.class,
        () -> aliasedBackend.readSnapshotFile("acme-ws", "cp-1", "leaf-link.md", 64));
  }

  @Test
  void listsChangesSinceSnapshotWithMillisecondPrecisionAndMissingSnapshotEmpty() throws Exception {
    var pools = Files.createDirectories(tempDir.resolve("snap-diff-pools"));
    var snapWs =
        Files.createDirectories(
            pools.resolve(
                "default/containers/acme-ws1/.zfs/snapshot/snapshot-cp-20261226100000-0001"
                    + "/rootfs/home/dev/workspace"));
    var unchanged = snapWs.resolve("same.txt");
    Files.writeString(unchanged, "same");
    Files.setLastModifiedTime(
        unchanged,
        java.nio.file.attribute.FileTime.from(Instant.parse("2026-12-26T10:00:00.250Z")));
    var modified = snapWs.resolve("a.txt");
    Files.writeString(modified, "hello");
    Files.setLastModifiedTime(
        modified, java.nio.file.attribute.FileTime.from(Instant.parse("2026-12-26T10:00:00.000Z")));
    var gone = snapWs.resolve("gone.txt");
    Files.writeString(gone, "bye");
    Files.setLastModifiedTime(
        gone, java.nio.file.attribute.FileTime.from(Instant.parse("2026-12-26T10:00:00.000Z")));

    var shell =
        new ScriptedShellExecutor()
            .onOk("incus config device get acme-ws1 root pool", "default\n")
            .onOk(
                "find /home/dev/workspace",
                "same.txt\t4\t1798279200.250\n"
                    + "a.txt\t6\t1798279201.000\n"
                    + "new.txt\t4\t1798279201.000\n");
    var backend = new IncusDocumentBackend(shell, pools);
    var changes =
        backend
            .listChangesSinceSnapshot("acme-ws1", "cp-20261226100000-0001", 6, 100)
            .orElseThrow();
    assertEquals(3, changes.changes().size());
    assertEquals("a.txt", changes.changes().get(0).relativePath());
    assertEquals("modified", changes.changes().get(0).status());
    assertEquals("gone.txt", changes.changes().get(1).relativePath());
    assertEquals("deleted", changes.changes().get(1).status());
    assertEquals("new.txt", changes.changes().get(2).relativePath());
    assertEquals("added", changes.changes().get(2).status());

    // Missing snapshot returns Optional.empty().
    assertEquals(
        Optional.empty(),
        backend.listChangesSinceSnapshot("acme-ws1", "cp-20261226100000-missing", 6, 100));

    // Symlinked intermediate segment inside rootfs (home/dev -> host dir) is rejected.
    var evilSnapRootfs =
        Files.createDirectories(
            pools.resolve(
                "default/containers/acme-ws1/.zfs/snapshot/snapshot-cp-20261226100000-evil/rootfs/home"));
    var hostTarget = Files.createDirectories(tempDir.resolve("host-target/workspace"));
    Files.writeString(hostTarget.resolve("secret.txt"), "nope");
    Files.createSymbolicLink(evilSnapRootfs.resolve("dev"), tempDir.resolve("host-target"));
    assertEquals(
        Optional.empty(),
        backend.listChangesSinceSnapshot("acme-ws1", "cp-20261226100000-evil", 6, 100));
  }

  @Test
  void detectsDepthCapTruncationInBothSnapshotWalkAndContainerFind() throws Exception {
    // Depth-7 file under depth-6 directory triggers truncated=true on WorkspaceTreeWalker.walk.
    var root = Files.createDirectories(tempDir.resolve("deep-ws"));
    var deepDir = Files.createDirectories(root.resolve("a/b/c/d/e/f"));
    Files.writeString(deepDir.resolve("deep.java"), "class Deep {}");
    var shallowWalk = WorkspaceTreeWalker.walk(root, 6, 4_000, 1024 * 1024);
    assertEquals(List.of(), shallowWalk.files());
    assertEquals(true, shallowWalk.truncated());

    // Empty depth-6 directory does NOT trigger false-positive truncation.
    var emptyRoot = Files.createDirectories(tempDir.resolve("empty-deep-ws"));
    Files.createDirectories(emptyRoot.resolve("a/b/c/d/e/f"));
    var emptyWalk = WorkspaceTreeWalker.walk(emptyRoot, 6, 4_000, 1024 * 1024);
    assertEquals(false, emptyWalk.truncated());

    // Container-side find depth marker ("\tD\t6") marks FindOutput.truncated() = true without
    // polluting the parsed file list.
    var depthShell =
        new ScriptedShellExecutor()
            .onOk("find /home/dev/workspace", "src/App.java\t12\t1700000000.0\n\tD\t6\n");
    var findOut = IncusWorkspaceFind.readOutput(depthShell, "acme-ws", 6, 4_000, 1024 * 1024);
    assertEquals(true, findOut.truncated());
    assertEquals(1, SnapshotDiff.parseFindOutputMillis(findOut.stdout(), 4_000).size());

    // Non-zero git status exit returns Optional.empty() changedCount (never exact 0).
    var errGitShell =
        new ScriptedShellExecutor()
            .onOk("find /home/dev/workspace", "README.md\t5\t1700000000.0\n")
            .on("--porcelain=v1", new ScriptedShellExecutor.Result(128, "", "not a git repo"));
    var errListing =
        new IncusDocumentBackend(errGitShell).listWorkspaceWithChanges("acme-ws", 6, 100);
    assertEquals(Optional.empty(), errListing.changedCount());
  }

  @Test
  void throwsWhenPortCommandFails() {
    var shell = new ScriptedShellExecutor().onFail("ss -ltnpH", "err");
    var backend = new IncusDocumentBackend(shell);

    assertThrows(IOException.class, () -> backend.listListeningPorts("acme-ws"));
  }
}
