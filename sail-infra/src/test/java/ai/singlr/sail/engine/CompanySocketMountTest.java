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
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.ServerSocketChannel;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.Comparator;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

final class CompanySocketMountTest {

  @TempDir Path tempDir;

  @Test
  void ensureAttachedAddsSkipsReplacesAndEnforcesHostAndLeafPermissions() throws Exception {
    var locks = tempDir.resolve("locks");
    var root = tempDir.resolve("co");
    var expectedDir = CompanySocketMount.hostDirFor(root, "acme-ws");

    var firstShell =
        new ScriptedShellExecutor()
            .onOk("incus config device show acme-ws", "")
            .onOk(
                "incus config device add acme-ws sail-company-sock disk source="
                    + expectedDir
                    + " path="
                    + CompanySocketMount.CONTAINER_DIR,
                "");
    var attached = CompanySocketMount.ensureAttached(firstShell, locks, root, "acme-ws");
    assertEquals(expectedDir, attached);
    assertEquals("rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(root)));
    assertEquals(
        "rwx--x--x", PosixFilePermissions.toString(Files.getPosixFilePermissions(attached)));
    assertTrue(CompanySocketMount.containerSocketPath("sess-1").startsWith("/var/lib/sail/co/s-"));

    var matchingYaml =
        """
        sail-company-sock:
          type: disk
          source: %s
          path: %s
        """
            .formatted(expectedDir, CompanySocketMount.CONTAINER_DIR);
    var secondShell =
        new ScriptedShellExecutor().onOk("incus config device show acme-ws", matchingYaml);
    CompanySocketMount.ensureAttached(secondShell, locks, root, "acme-ws");
    assertEquals(List.of("incus config device show acme-ws"), secondShell.invocations());

    var staleYaml =
        """
        sail-company-sock:
          type: disk
          source: /wrong/path
          path: %s
        """
            .formatted(CompanySocketMount.CONTAINER_DIR);
    var replaceShell =
        new ScriptedShellExecutor()
            .onOk("incus config device show acme-ws", staleYaml)
            .onOk("incus config device remove acme-ws sail-company-sock", "")
            .onOk(
                "incus config device add acme-ws sail-company-sock disk source="
                    + expectedDir
                    + " path="
                    + CompanySocketMount.CONTAINER_DIR,
                "");
    CompanySocketMount.ensureAttached(replaceShell, locks, root, "acme-ws");
    assertEquals(3, replaceShell.invocations().size());
  }

  @Test
  void refusesTemplateAndSymlinksAndDetachesIdempotently() throws Exception {
    var locks = tempDir.resolve("locks");
    var root = tempDir.resolve("co");
    var unusedShell = new ScriptedShellExecutor();
    assertThrows(
        IllegalArgumentException.class,
        () -> CompanySocketMount.ensureAttached(unusedShell, locks, root, "acme--tmpl"));

    var realTarget = Files.createDirectories(tempDir.resolve("real"));
    var symlinkRoot = Files.createSymbolicLink(tempDir.resolve("link-co"), realTarget);
    assertThrows(
        IOException.class,
        () -> CompanySocketMount.ensureAttached(unusedShell, locks, symlinkRoot, "acme-ws"));

    var detachShell =
        new ScriptedShellExecutor()
            .on(
                "incus config device remove acme-ws sail-company-sock",
                new ShellExec.Result(1, "", "Error: Device \"sail-company-sock\" doesn't exist"));
    CompanySocketMount.detach(detachShell, locks, "acme-ws");
    assertEquals(
        List.of("incus config device remove acme-ws sail-company-sock"), detachShell.invocations());
  }

  @Test
  void sweepStaleSocketsDeletesOnlyUnixSocketsAndPreservesRegularFiles() throws Exception {
    var root = Files.createTempDirectory(Path.of("/tmp").toRealPath(), "sc");
    try {
      var leaf = Files.createDirectories(root.resolve("abcdef012345"));
      var staleSock = leaf.resolve("s-111111111111.sock");
      assertTrue(
          staleSock.toString().length() <= 90,
          "Socket path must stay safely under macOS 104-byte sun_path limit: " + staleSock);
      try (var server = ServerSocketChannel.open(StandardProtocolFamily.UNIX)) {
        server.bind(UnixDomainSocketAddress.of(staleSock));
      }
      var regular = leaf.resolve("keep.sock");
      Files.writeString(regular, "not a socket");
      var other = leaf.resolve("notes.txt");
      Files.writeString(other, "keep");

      var removed = CompanySocketMount.sweepStaleSockets(root);
      assertEquals(1, removed);
      assertFalse(Files.exists(staleSock));
      assertTrue(Files.exists(regular));
      assertTrue(Files.exists(other));
      assertEquals(0, CompanySocketMount.sweepStaleSockets(tempDir.resolve("missing")));
      assertEquals(Path.of("/var/lib/sail/co"), SailPaths.companySocketContainerDir());
      assertTrue(SailPaths.companySocketsHostDir().endsWith("co"));
    } finally {
      deleteRecursively(root);
    }
  }

  private static void deleteRecursively(Path root) throws IOException {
    if (!Files.exists(root)) {
      return;
    }
    try (var walk = Files.walk(root)) {
      for (var path : walk.sorted(Comparator.reverseOrder()).toList()) {
        Files.deleteIfExists(path);
      }
    }
  }
}
