/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.harness.Harnesses;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/** Security and isolation invariants for {@link PersonAuthStore}. */
class PersonAuthStoreTest {

  @TempDir Path tempDir;

  @Test
  void persistedPathsComeDirectlyFromAllHarnesses() {
    var expected =
        Harnesses.all().stream()
            .flatMap(harness -> harness.storedLogins().stream())
            .distinct()
            .toList();

    assertEquals(expected, PersonAuthStore.persistedPaths());
    assertTrue(
        PersonAuthStore.persistedPaths()
            .containsAll(
                List.of(
                    ".claude/.credentials.json",
                    ".claude.json",
                    ".claude/backups",
                    ".codex/auth.json",
                    ".gemini")));
  }

  @Test
  void sailPathsPersonAuthDirLivesUnderDataDir() {
    assertEquals(SailPaths.dataDir().resolve("person-auth"), SailPaths.personAuthDir());
  }

  @Test
  void rejectsUnsafePersonIds() {
    var store = new PersonAuthStore(tempDir.resolve("person-auth"));
    var unsafe =
        List.of(
            "",
            "   ",
            ".",
            "..",
            "../other",
            "a..b",
            "a/b",
            "a\\b",
            "fde\0null",
            "-leading",
            ".hidden",
            "a".repeat(129));
    assertThrows(IllegalArgumentException.class, () -> store.personDir(null));
    assertThrows(IllegalArgumentException.class, () -> store.clear(null));
    for (var bad : unsafe) {
      assertThrows(
          IllegalArgumentException.class,
          () -> store.personDir(bad),
          "personDir should reject: " + bad);
      assertThrows(
          IllegalArgumentException.class, () -> store.clear(bad), "clear should reject: " + bad);
    }
  }

  @Test
  @EnabledOnOs({OS.LINUX, OS.MAC})
  void personDirCreatesPrivateDirectoriesAndIsolatesUsers() throws IOException {
    var root = tempDir.resolve("nested/person-auth");
    var store = new PersonAuthStore(root);

    var alice = store.personDir("fde_alice");
    var bob = store.personDir("fde_bob");

    assertEquals(root.toRealPath(), alice.getParent());
    assertEquals(root.toRealPath(), bob.getParent());
    assertEquals("rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(root)));
    assertEquals("rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(alice)));
    assertEquals("rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(bob)));

    Files.setPosixFilePermissions(alice, PosixFilePermissions.fromString("rwxr-xr-x"));
    store.personDir("fde_alice");
    assertEquals(
        "rwx------",
        PosixFilePermissions.toString(Files.getPosixFilePermissions(alice)),
        "re-calling personDir repairs relaxed permissions");
  }

  @Test
  @EnabledOnOs({OS.LINUX, OS.MAC})
  void personDirRefusesSymlinksAndRegularFiles() throws IOException {
    var root = tempDir.resolve("person-auth");
    var outside = Files.createDirectories(tempDir.resolve("outside"));
    var store = new PersonAuthStore(root);

    store.personDir("fde_ok");
    Files.createSymbolicLink(root.resolve("fde_evil"), outside);
    assertThrows(IOException.class, () -> store.personDir("fde_evil"));

    Files.writeString(root.resolve("fde_file"), "not a dir");
    assertThrows(IOException.class, () -> store.personDir("fde_file"));

    var linkRoot = tempDir.resolve("link-root");
    Files.createSymbolicLink(linkRoot, outside);
    var linkedStore = new PersonAuthStore(linkRoot);
    assertThrows(IOException.class, () -> linkedStore.personDir("fde_alice"));
  }

  @Test
  @EnabledOnOs({OS.LINUX, OS.MAC})
  void clearDeletesOnlyTargetPersonWithoutFollowingSymlinks() throws IOException {
    var root = tempDir.resolve("person-auth");
    var store = new PersonAuthStore(root);
    store.clear("fde_missing");

    var alice = store.personDir("fde_alice");
    var bob = store.personDir("fde_bob");
    var outside = Files.createDirectories(tempDir.resolve("outside"));
    var outsideSecret = Files.writeString(outside.resolve("keep.txt"), "do-not-delete");

    var aliceCodex = Files.createDirectories(alice.resolve(".codex"));
    Files.writeString(aliceCodex.resolve("auth.json"), "{\"token\":\"alice\"}");
    var readOnlySub = Files.createDirectories(alice.resolve(".gemini/locked"));
    Files.writeString(readOnlySub.resolve("creds.json"), "{\"google\":\"x\"}");
    Files.setPosixFilePermissions(readOnlySub, PosixFilePermissions.fromString("r-x------"));
    Files.createSymbolicLink(alice.resolve("escape-link"), outside);
    var bobCodex = Files.createDirectories(bob.resolve(".codex"));
    var bobAuth = Files.writeString(bobCodex.resolve("auth.json"), "{\"token\":\"bob\"}");

    store.clear("fde_alice");

    assertFalse(Files.exists(alice));
    assertTrue(Files.exists(outsideSecret), "symlink target outside root must not be deleted");
    assertEquals("do-not-delete", Files.readString(outsideSecret));
    assertTrue(Files.exists(bobAuth), "another person's auth directory must stay untouched");
    assertEquals("{\"token\":\"bob\"}", Files.readString(bobAuth));

    Files.createSymbolicLink(root.resolve("fde_link"), outside);
    assertThrows(IOException.class, () -> store.clear("fde_link"));
    assertTrue(Files.exists(outsideSecret));
  }
}
