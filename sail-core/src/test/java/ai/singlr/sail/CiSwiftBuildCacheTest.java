/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.FileTime;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * {@code ci/swift-build-cache}: the key's part for sources, and what makes a restored build usable
 * without being trusted. A file is left at the one fixed time only when its content is what the
 * restored build was made from, so that SwiftPM compiles again every other one.
 */
class CiSwiftBuildCacheTest {

  private static final Path SCRIPT = Path.of("..", "ci", "swift-build-cache").toAbsolutePath();
  private static final FileTime CHECKOUT = FileTime.from(Instant.parse("2026-12-15T12:00:00Z"));

  @TempDir Path repo;

  @BeforeEach
  void aPackageOfThreeFilesBesideAnother() throws Exception {
    git("init", "-q");
    var script = repo.resolve("ci/swift-build-cache");
    Files.createDirectories(script.getParent());
    Files.copy(SCRIPT, script, StandardCopyOption.REPLACE_EXISTING);
    script.toFile().setExecutable(true);
    write("kit/Package.swift", "package\n");
    write("kit/Sources/A.swift", "a\n");
    write("kit/Sources/B.swift", "b\n");
    write("app/Sources/App.swift", "app\n");
    git("add", "-A");
  }

  @Test
  void theHashIsOfContentAloneNotOfTimes() throws Exception {
    var before = hash("kit", "app");
    touch("kit/Sources/A.swift", FileTime.from(Instant.parse("2020-01-01T00:00:00Z")));
    write("kit/untracked.swift", "not tracked\n");

    assertEquals(before, hash("kit", "app"));
  }

  @Test
  void theHashChangesWithAContentASourceAFolderOrAFilesName() throws Exception {
    var before = hash("kit");

    write("kit/Sources/A.swift", "a changed\n");
    var edited = hash("kit");
    assertNotEquals(before, edited);

    write("kit/Sources/A.swift", "a\n");
    assertEquals(before, hash("kit"));

    git("mv", "kit/Sources/B.swift", "kit/Sources/C.swift");
    assertNotEquals(before, hash("kit"));
    assertNotEquals(hash("kit"), hash("kit", "app"));
  }

  @Test
  void aColdBuildGivesEveryFileTheOneFixedTime() throws Exception {
    var ran = prepare(".build-kit", "kit");

    assertTrue(ran.contains("cold"), ran);
    var fixed = time("kit/Package.swift");
    assertTrue(fixed.compareTo(CHECKOUT) < 0);
    assertEquals(fixed, time("kit/Sources/A.swift"));
    assertEquals(fixed, time("kit/Sources/B.swift"));
    assertEquals(CHECKOUT, time("app/Sources/App.swift"));
    assertTrue(Files.isRegularFile(repo.resolve(".build-kit/source-manifest")));
  }

  @Test
  void aWarmBuildLeavesChangedAndNewFilesAtTheirOwnTimeAndTheRestAtTheFixedOne() throws Exception {
    prepare(".build-kit", "kit");
    var fixed = time("kit/Package.swift");

    for (var path : List.of("kit/Package.swift", "kit/Sources/A.swift", "kit/Sources/B.swift")) {
      touch(path, CHECKOUT);
    }
    write("kit/Sources/B.swift", "b is changed\n");
    touch("kit/Sources/B.swift", CHECKOUT);
    write("kit/Sources/New.swift", "new\n");
    touch("kit/Sources/New.swift", CHECKOUT);
    git("add", "-A");

    var ran = prepare(".build-kit", "kit");

    assertTrue(ran.contains("warm"), ran);
    assertTrue(ran.contains("2 of 4 files"), ran);
    assertEquals(fixed, time("kit/Package.swift"));
    assertEquals(fixed, time("kit/Sources/A.swift"));
    assertEquals(CHECKOUT, time("kit/Sources/B.swift"));
    assertEquals(CHECKOUT, time("kit/Sources/New.swift"));
  }

  @Test
  void aFileChangedBackAndForthIsNeverTakenForTheBuildsOwn() throws Exception {
    prepare(".build-kit", "kit");
    write("kit/Sources/A.swift", "a, edited and broken\n");
    touch("kit/Sources/A.swift", CHECKOUT);
    git("add", "-A");
    prepare(".build-kit", "kit");
    assertEquals(CHECKOUT, time("kit/Sources/A.swift"));

    write("kit/Sources/A.swift", "a, broken differently\n");
    touch("kit/Sources/A.swift", CHECKOUT);
    git("add", "-A");
    prepare(".build-kit", "kit");

    assertEquals(CHECKOUT, time("kit/Sources/A.swift"));
  }

  @Test
  void aDeletedFileLeavesTheOthersAtTheFixedTime() throws Exception {
    prepare(".build-kit", "kit");
    var fixed = time("kit/Sources/A.swift");
    git("rm", "-q", "-f", "kit/Sources/B.swift");

    var ran = prepare(".build-kit", "kit");

    assertTrue(ran.contains("2 of 2 files"), ran);
    assertEquals(fixed, time("kit/Sources/A.swift"));
  }

  private FileTime time(String path) throws IOException {
    return Files.getLastModifiedTime(repo.resolve(path));
  }

  private void touch(String path, FileTime time) throws IOException {
    Files.setLastModifiedTime(repo.resolve(path), time);
  }

  private String hash(String... folders) throws Exception {
    var command = new ArrayList<>(List.of("bash", "ci/swift-build-cache", "hash"));
    command.addAll(Arrays.asList(folders));
    return run(command).strip();
  }

  private String prepare(String build, String... folders) throws Exception {
    var command = new ArrayList<>(List.of("bash", "ci/swift-build-cache", "prepare", build));
    command.addAll(Arrays.asList(folders));
    return run(command);
  }

  private void write(String path, String content) throws IOException {
    var file = repo.resolve(path);
    Files.createDirectories(file.getParent());
    Files.writeString(file, content);
    Files.setLastModifiedTime(file, CHECKOUT);
  }

  private String git(String... args) throws Exception {
    var command =
        new ArrayList<>(List.of("git", "-c", "user.name=CI", "-c", "user.email=ci@example.com"));
    command.addAll(Arrays.asList(args));
    return run(command);
  }

  private String run(List<String> command) throws Exception {
    var builder = new ProcessBuilder(command).directory(repo.toFile());
    builder.environment().put("GIT_CONFIG_GLOBAL", "/dev/null");
    builder.environment().put("GIT_CONFIG_NOSYSTEM", "1");
    var ran = Child.run(builder);
    assertEquals(0, ran.exit(), String.join(" ", command) + " failed: " + ran.stderr());
    return ran.stdout() + ran.stderr();
  }
}
