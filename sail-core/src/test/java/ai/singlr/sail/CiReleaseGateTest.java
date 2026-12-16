/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * {@code ci/release-gate}, the release's gate, over a real repository and a {@code gh} that answers
 * from files: a tagged commit needs its CI and Clients runs on main green, and a version bump
 * commit its parent's too.
 */
class CiReleaseGateTest {

  private static final Path CI = Path.of("..", "ci").toAbsolutePath();
  private static final String NO_JOBS = "{\"jobs\":[]}";
  private static final String FAKE_GH =
      """
      #!/usr/bin/env bash
      set -euo pipefail
      data=$GATE_FAKE
      [[ $1 == run ]] || exit 1
      case $2 in
        list)
          for ((i = 3; i <= $#; i++)); do
            case ${!i} in
              --workflow) workflow=${@:i+1:1} ;;
              --commit) commit=${@:i+1:1} ;;
            esac
          done
          [[ -f $data/list-$workflow-$commit ]] && cat "$data/list-$workflow-$commit" || true
          ;;
        watch)
          ;;
        view)
          id=$3
          case " $* " in
            *" conclusion "*) cat "$data/run-$id.conclusion" ;;
            *" url "*) echo "https://example.test/runs/$id" ;;
            *" jobs "*) cat "$data/run-$id.jobs" ;;
          esac
          ;;
      esac
      """;

  @TempDir Path temp;
  private Path repo;
  private Path data;
  private String parent;
  private String tagged;

  @BeforeEach
  void aParentAndACommitOnTopOfIt() throws Exception {
    repo = Files.createDirectories(temp.resolve("repo"));
    data = Files.createDirectories(temp.resolve("data"));
    var bin = Files.createDirectories(temp.resolve("bin"));
    Files.writeString(bin.resolve("gh"), FAKE_GH);
    bin.resolve("gh").toFile().setExecutable(true);
    git("init", "-q");
    for (var script : List.of("changes", "release-gate")) {
      var target = repo.resolve("ci").resolve(script);
      Files.createDirectories(target.getParent());
      Files.copy(CI.resolve(script), target, StandardCopyOption.REPLACE_EXISTING);
      target.toFile().setExecutable(true);
    }
    write("pom.xml", "<project>\n  <version>1.0.0</version>\n</project>\n");
    write("sail-core/src/main/java/A.java", "base\n");
    parent = commit();
  }

  @Test
  void aCommitWhoseCiAndClientsRunsPassedIsReleased() throws Exception {
    codeCommit();
    run("ci.yml", tagged, "11", "success", NO_JOBS);
    run("clients.yml", tagged, "12", "success", NO_JOBS);

    var ran = gate(tagged);

    assertEquals(0, ran.exit(), ran.stderr() + ran.stdout());
    assertTrue(ran.stdout().contains("clients.yml run 12 passed"), ran.stdout());
  }

  @Test
  void aRedClientsRunStopsTheReleaseAndNamesTheRunAndTheJob() throws Exception {
    codeCommit();
    run("ci.yml", tagged, "11", "success", NO_JOBS);
    run(
        "clients.yml",
        tagged,
        "12",
        "failure",
        "{\"jobs\":[{\"name\":\"SailApp drive (smoke)\",\"conclusion\":\"failure\"},"
            + "{\"name\":\"The darwin sail of this commit\",\"conclusion\":\"success\"}]}");

    var ran = gate(tagged);

    assertEquals(1, ran.exit());
    var said = ran.stdout();
    assertTrue(said.contains("clients.yml run 12 (https://example.test/runs/12)"), said);
    assertTrue(said.contains("\"SailApp drive (smoke)\" failure"), said);
    assertTrue(said.contains("ended failure"), said);
    assertTrue(!said.contains("The darwin sail of this commit\""), said);
  }

  @Test
  void aRedCiRunNamesItsFailedJobEvenWhenClientsPassed() throws Exception {
    codeCommit();
    run(
        "ci.yml",
        tagged,
        "11",
        "failure",
        "{\"jobs\":[{\"name\":\"Unit tests (sail-core)\",\"conclusion\":\"cancelled\"}]}");
    run("clients.yml", tagged, "12", "success", NO_JOBS);

    var ran = gate(tagged);

    assertEquals(1, ran.exit());
    assertTrue(ran.stdout().contains("ci.yml run 11"), ran.stdout());
    assertTrue(ran.stdout().contains("\"Unit tests (sail-core)\" cancelled"), ran.stdout());
  }

  @Test
  void aCommitWithNoClientsRunIsRefused() throws Exception {
    codeCommit();
    run("ci.yml", tagged, "11", "success", NO_JOBS);

    var ran = gate(tagged);

    assertEquals(1, ran.exit());
    assertTrue(ran.stdout().contains("No clients.yml run on main for " + tagged), ran.stdout());
  }

  @Test
  void aVersionBumpWhoseOwnAndParentRunsPassedIsReleased() throws Exception {
    bumpCommit("<version>1.0.0</version>", "<version>1.0.1</version>");
    run("ci.yml", tagged, "21", "success", NO_JOBS);
    run("clients.yml", tagged, "22", "success", NO_JOBS);
    run("ci.yml", parent, "11", "success", NO_JOBS);
    run("clients.yml", parent, "12", "success", NO_JOBS);

    var ran = gate(tagged);

    assertEquals(0, ran.exit(), ran.stdout());
    assertTrue(ran.stdout().contains("is a version bump"), ran.stdout());
    assertTrue(ran.stdout().contains("clients.yml run 12 passed for " + parent), ran.stdout());
  }

  @Test
  void aVersionBumpWhoseParentClientsRunIsRedIsRefusedNamingTheParentsJob() throws Exception {
    bumpCommit("<version>1.0.0</version>", "<version>1.0.1</version>");
    run("ci.yml", tagged, "21", "success", NO_JOBS);
    run("clients.yml", tagged, "22", "success", NO_JOBS);
    run("ci.yml", parent, "11", "success", NO_JOBS);
    run(
        "clients.yml",
        parent,
        "12",
        "failure",
        "{\"jobs\":[{\"name\":\"SailApp suites (shard 2 of 3)\",\"conclusion\":\"failure\"}]}");

    var ran = gate(tagged);

    assertEquals(1, ran.exit());
    assertTrue(ran.stdout().contains("clients.yml run 12"), ran.stdout());
    assertTrue(ran.stdout().contains("the parent of the version bump " + tagged), ran.stdout());
    assertTrue(ran.stdout().contains("\"SailApp suites (shard 2 of 3)\" failure"), ran.stdout());
  }

  @Test
  void aVersionBumpIsStillHeldToItsOwnRuns() throws Exception {
    bumpCommit("<version>1.0.0</version>", "<version>1.0.1</version>");
    run("ci.yml", tagged, "21", "success", NO_JOBS);
    run("ci.yml", parent, "11", "success", NO_JOBS);
    run("clients.yml", parent, "12", "success", NO_JOBS);

    var ran = gate(tagged);

    assertEquals(1, ran.exit());
    assertTrue(ran.stdout().contains("No clients.yml run on main for " + tagged), ran.stdout());
  }

  @Test
  void aBumpThatAlsoChangesADependencyIsHeldToTheCommitsOwnProofAlone() throws Exception {
    write(
        "pom.xml",
        "<project>\n"
            + "  <version>1.0.1</version>\n"
            + "  <dependency><version>2.0.0</version></dependency>\n"
            + "</project>\n");
    tagged = commit();
    run("ci.yml", tagged, "21", "success", NO_JOBS);
    run("clients.yml", tagged, "22", "success", NO_JOBS);

    var ran = gate(tagged);

    assertEquals(0, ran.exit(), ran.stdout());
    assertTrue(!ran.stdout().contains("is a version bump"), ran.stdout());
  }

  private void codeCommit() throws Exception {
    write("sail-core/src/main/java/A.java", "changed\n");
    tagged = commit();
  }

  private void bumpCommit(String from, String to) throws Exception {
    write("pom.xml", Files.readString(repo.resolve("pom.xml")).replace(from, to));
    write("CHANGELOG.md", "## 1.0.1\n");
    tagged = commit();
  }

  private void run(String workflow, String sha, String id, String conclusion, String jobs)
      throws IOException {
    Files.writeString(data.resolve("list-" + workflow + "-" + sha), id + "\n");
    Files.writeString(data.resolve("run-" + id + ".conclusion"), conclusion + "\n");
    Files.writeString(data.resolve("run-" + id + ".jobs"), jobs);
  }

  private Child.Ended gate(String sha) throws Exception {
    var builder =
        new ProcessBuilder("bash", "ci/release-gate", sha)
            .directory(repo.toFile())
            .redirectErrorStream(false);
    builder.environment().put("PATH", temp.resolve("bin") + ":" + System.getenv("PATH"));
    builder.environment().put("GATE_FAKE", data.toString());
    builder.environment().put("GITHUB_REPOSITORY", "owner/repo");
    builder.environment().put("RUN_ATTEMPTS", "1");
    builder.environment().put("RUN_WAIT", "0");
    return Child.run(builder);
  }

  private String commit() throws Exception {
    git("add", "-A");
    git("commit", "-q", "--allow-empty", "-m", "change");
    return git("rev-parse", "HEAD").strip();
  }

  private void write(String path, String content) throws IOException {
    var file = repo.resolve(path);
    Files.createDirectories(file.getParent());
    Files.writeString(file, content);
  }

  private String git(String... args) throws Exception {
    var command =
        new ArrayList<>(List.of("git", "-c", "user.name=CI", "-c", "user.email=ci@example.com"));
    command.addAll(Arrays.asList(args));
    var builder = new ProcessBuilder(command).directory(repo.toFile());
    builder.environment().put("GIT_CONFIG_GLOBAL", "/dev/null");
    builder.environment().put("GIT_CONFIG_NOSYSTEM", "1");
    var ran = Child.run(builder);
    assertEquals(0, ran.exit(), String.join(" ", command) + " failed: " + ran.stderr());
    return ran.stdout();
  }
}
