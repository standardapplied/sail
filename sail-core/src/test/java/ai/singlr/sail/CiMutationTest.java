/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Tests {@code ci/mutation}: shard partitioning over {@code ai.singlr.sail.api.*}, multi-shard XML
 * score aggregation and floor enforcement, and {@code diff --dry-run} class/test selection.
 */
class CiMutationTest {

  private static final Path REPO_ROOT = Path.of("..").toAbsolutePath().normalize();
  private static final Path SCRIPT = REPO_ROOT.resolve("ci/mutation");

  @TempDir Path tempDir;

  @Test
  void apiClassesPartitionsAllApiClassesAcrossTwelveShardsWithoutOverlapOrDrops() throws Exception {
    var allRes = run(REPO_ROOT, SCRIPT.toString(), "api-classes");
    assertEquals(0, allRes.exitCode(), allRes.stderr());
    var all = lines(allRes.stdout());
    assertTrue(all.size() > 100, "expected api.* classes, got " + all.size());
    assertTrue(all.stream().noneMatch(c -> c.endsWith(".package-info")));

    var seen = new HashSet<String>();
    for (var shard = 1; shard <= 12; shard++) {
      var res =
          run(REPO_ROOT, SCRIPT.toString(), "api-classes", "--shard", String.valueOf(shard), "12");
      assertEquals(0, res.exitCode(), res.stderr());
      var part = lines(res.stdout());
      assertFalse(part.isEmpty(), "shard " + shard + " must not be empty");
      for (var cls : part) {
        assertTrue(seen.add(cls), "duplicate class across shards: " + cls);
      }
    }
    assertEquals(new HashSet<>(all), seen);
  }

  @Test
  void scoreAggregatesMultipleShardXmlsEnforcesFloorAndRejectsEmptyOrBrokenReports()
      throws Exception {
    var reports = Files.createDirectories(tempDir.resolve("reports"));
    Files.writeString(
        reports.resolve("mutations.xml"),
        """
        <mutations>
          <mutation detected='false' status='SURVIVED'><mutatedClass>ai.singlr.sail.api.StaleUnsharded</mutatedClass></mutation>
        </mutations>
        """);
    Files.writeString(
        reports.resolve("mutations-shard-1.xml"),
        """
        <mutations>
          <mutation detected='true' status='KILLED'><mutatedClass>ai.singlr.sail.api.Alpha</mutatedClass></mutation>
          <mutation detected='true' status='TIMED_OUT'><mutatedClass>ai.singlr.sail.api.Alpha</mutatedClass></mutation>
          <mutation detected='false' status='NON_VIABLE'><mutatedClass>ai.singlr.sail.api.Alpha</mutatedClass></mutation>
        </mutations>
        """);
    Files.writeString(
        reports.resolve("mutations-shard-2.xml"),
        """
        <mutations>
          <mutation detected='false' status='SURVIVED'><mutatedClass>ai.singlr.sail.api.Beta</mutatedClass></mutation>
          <mutation detected='false' status='NO_COVERAGE'><mutatedClass>ai.singlr.sail.api.Beta</mutatedClass></mutation>
          <mutation detected='true' status='KILLED'><mutatedClass>ai.singlr.sail.api.Beta</mutatedClass></mutation>
          <mutation detected='true' status='KILLED'><mutatedClass>ai.singlr.sail.api.Beta</mutatedClass></mutation>
        </mutations>
        """);

    var pass =
        run(REPO_ROOT, SCRIPT.toString(), "score", "--expect-files", "2", reports.toString(), "66");
    assertEquals(0, pass.exitCode(), pass.stderr());
    assertTrue(pass.stdout().contains("4/6 mutants killed (66%"), pass.stdout());
    assertTrue(pass.stdout().contains("no_coverage=1"), pass.stdout());
    assertTrue(pass.stdout().contains("Beta: 2 survived / 4 total"), pass.stdout());
    assertFalse(pass.stdout().contains("StaleUnsharded"), pass.stdout());

    var wrongCount =
        run(REPO_ROOT, SCRIPT.toString(), "score", "--expect-files", "3", reports.toString(), "0");
    assertNotEquals(0, wrongCount.exitCode());
    assertTrue(wrongCount.stderr().contains("expected 3 shard report(s)"), wrongCount.stderr());

    var fail = run(REPO_ROOT, SCRIPT.toString(), "score", reports.toString(), "67");
    assertNotEquals(0, fail.exitCode());
    assertTrue(fail.stderr().contains("below floor 67%"), fail.stderr());

    var emptyDir = Files.createDirectories(tempDir.resolve("empty"));
    assertNotEquals(
        0, run(REPO_ROOT, SCRIPT.toString(), "score", emptyDir.toString(), "0").exitCode());

    var zeroDir = Files.createDirectories(tempDir.resolve("zero"));
    Files.writeString(zeroDir.resolve("mutations.xml"), "<mutations></mutations>");
    assertNotEquals(
        0, run(REPO_ROOT, SCRIPT.toString(), "score", zeroDir.toString(), "0").exitCode());

    var brokenDir = Files.createDirectories(tempDir.resolve("broken"));
    Files.writeString(brokenDir.resolve("mutations.xml"), "<mutations><unclosed>");
    assertNotEquals(
        0, run(REPO_ROOT, SCRIPT.toString(), "score", brokenDir.toString(), "0").exitCode());
  }

  @Test
  void diffDryRunSelectsChangedAccessCliAndApiClassesAndMatchingApiTests() throws Exception {
    var repo = Files.createDirectories(tempDir.resolve("repo"));
    run(repo, "git", "init", "-q");
    var script = repo.resolve("ci/mutation");
    Files.createDirectories(script.getParent());
    Files.copy(SCRIPT, script, StandardCopyOption.REPLACE_EXISTING);
    script.toFile().setExecutable(true);

    write(repo, "sail-core/src/main/java/ai/singlr/sail/access/Policy.java", "class Policy {}\n");
    write(
        repo,
        "sail-infra/src/main/java/ai/singlr/sail/commands/CliCommand.java",
        "class CliCommand {}\n");
    write(
        repo,
        "sail-infra/src/main/java/ai/singlr/sail/api/FieldError.java",
        "class FieldError {}\n");
    write(repo, "sail-infra/src/main/java/ai/singlr/sail/api/Removed.java", "class Removed {}\n");
    write(
        repo,
        "sail-infra/src/test/java/ai/singlr/sail/api/FieldErrorTest.java",
        "class FieldErrorTest { FieldError e; }\n");
    write(
        repo,
        "sail-infra/src/test/java/ai/singlr/sail/api/UnrelatedTest.java",
        "class UnrelatedTest {}\n");
    run(repo, "git", "add", "-A");
    run(repo, "git", "-c", "user.name=Test", "-c", "user.email=t@t", "commit", "-qm", "base");

    Files.delete(repo.resolve("sail-infra/src/main/java/ai/singlr/sail/api/Removed.java"));
    var clean = run(repo, script.toString(), "diff", "--dry-run", "HEAD");
    assertEquals(0, clean.exitCode(), clean.stderr());
    assertTrue(
        clean.stdout().contains("no access.*, api.*, or CliCommand classes changed"),
        clean.stdout());

    write(
        repo,
        "sail-core/src/main/java/ai/singlr/sail/access/Policy.java",
        "class Policy { int x; }\n");
    write(
        repo,
        "sail-infra/src/main/java/ai/singlr/sail/commands/CliCommand.java",
        "class CliCommand { int x; }\n");
    write(
        repo,
        "sail-infra/src/main/java/ai/singlr/sail/api/FieldError.java",
        "class FieldError { int x; }\n");

    var dirty = run(repo, script.toString(), "diff", "--dry-run", "HEAD");
    assertEquals(0, dirty.exitCode(), dirty.stderr());
    assertTrue(
        dirty
            .stdout()
            .contains(
                "access targetClasses=ai.singlr.sail.access.Policy,ai.singlr.sail.access.Policy$*"),
        dirty.stdout());
    assertTrue(
        dirty
            .stdout()
            .contains(
                "cli targetClasses=ai.singlr.sail.commands.CliCommand,ai.singlr.sail.commands.CliCommand$*"),
        dirty.stdout());
    assertTrue(
        dirty
            .stdout()
            .contains(
                "api targetClasses=ai.singlr.sail.api.FieldError,ai.singlr.sail.api.FieldError$* targetTests=ai.singlr.sail.api.FieldErrorTest"),
        dirty.stdout());
    assertFalse(dirty.stdout().contains("UnrelatedTest"), dirty.stdout());
  }

  private static void write(Path root, String relative, String content) throws IOException {
    var path = root.resolve(relative);
    Files.createDirectories(path.getParent());
    Files.writeString(path, content);
  }

  private static List<String> lines(String text) {
    var out = new ArrayList<String>();
    for (var line : text.split("\n")) {
      var trimmed = line.trim();
      if (!trimmed.isEmpty()) {
        out.add(trimmed);
      }
    }
    return out;
  }

  private static Output run(Path cwd, String... command) throws Exception {
    var pb = new ProcessBuilder(command).directory(cwd.toFile());
    var proc = pb.start();
    var stdout = new String(proc.getInputStream().readAllBytes());
    var stderr = new String(proc.getErrorStream().readAllBytes());
    var code = proc.waitFor();
    return new Output(code, stdout, stderr);
  }

  private record Output(int exitCode, String stdout, String stderr) {}
}
