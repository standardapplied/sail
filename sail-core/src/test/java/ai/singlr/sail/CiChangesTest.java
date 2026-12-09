/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

/**
 * {@code ci/changes}, the one decision of which lanes a change runs, over a real repository: a base
 * commit holding a file in each place a lane reads or does not, and a change on top of it.
 */
class CiChangesTest {

  private static final Path ROOT = Path.of("..").toAbsolutePath().normalize();
  private static final Path SCRIPT = ROOT.resolve("ci/changes");
  private static final List<String> FILES =
      List.of(
          "sail-core/src/main/java/A.java",
          "sail-core/src/test/java/ATest.java",
          "sail-core/pom.xml",
          "pom.xml",
          ".github/actions/maven-cache/action.yml",
          ".github/actions/incus/action.yml",
          ".github/actions/swift-packages/action.yml",
          "clients/SailApp/App.swift",
          "clients/SailKit/Kit.swift",
          "CHANGELOG.md",
          "ARCHITECTURE.md",
          "README.md",
          ".github/workflows/ci.yml",
          ".github/workflows/clients.yml",
          ".github/workflows/darwin-sail.yml",
          "ci/changes");
  private static final List<String> EVERY_LANE =
      List.of(
          "clients=true",
          "mac=true",
          "sail=true",
          "kit=true",
          "phone=true",
          "ci=true",
          "terminal=true");

  @TempDir Path repo;
  private String base;

  @BeforeEach
  void aBaseHoldingEveryKindOfPath() throws Exception {
    git("init", "-q");
    for (var file : FILES) {
      write(file, "base\n");
    }
    base = commit();
  }

  @ParameterizedTest(
      name =
          "{0} changed in a {1}: ci={2}, terminal={3}, clients={4}, mac={5}, sail={6}, kit={7}, phone={8}")
  @CsvSource({
    "clients/SailApp/App.swift, pull_request, false, false, true, true, false, false, false",
    "clients/SailApp/App.swift CHANGELOG.md, pull_request, false, false, true, true, false, false, false",
    "ARCHITECTURE.md CHANGELOG.md, pull_request, false, false, false, false, false, false, false",
    "changes/a-change.md, pull_request, false, false, false, false, false, false, false",
    "clients/SailApp/App.swift changes/a-change.md, pull_request, false, false, true, true, false, false, false",
    "clients/SailPhone/Phone.swift, pull_request, false, false, true, true, false, false, true",
    "clients/SailPhone/Phone.swift sail-core/src/test/java/ATest.java, pull_request, true, true, true, true, false, false, true",
    "clients/SailApp/Fonts/Mono.ttf, pull_request, false, false, true, true, false, false, true",
    "clients/SailApp/Tests/Goldens/frames/vim-dark.png, pull_request, false, false, true, true, false, false, true",
    ".github/workflows/clients.yml, pull_request, false, false, true, true, false, true, true",
    ".github/workflows/darwin-sail.yml, pull_request, false, false, true, true, false, false, false",
    ".github/workflows/darwin-sail.yml, push, true, true, true, true, false, false, false",
    "clients/SailKit/Kit.swift, pull_request, false, true, true, true, false, true, true",
    "clients/SailKit/Kit.swift clients/SailApp/App.swift, pull_request, false, true, true, true, false, true, true",
    "clients/SailKit/Tests/Goldens/http/a.json, pull_request, true, true, true, true, false, true, true",
    "sail-core/src/main/java/A.java, pull_request, true, true, true, false, true, false, false",
    "sail-core/pom.xml, pull_request, true, true, true, false, true, false, false",
    "pom.xml, pull_request, true, true, true, false, true, false, false",
    ".github/actions/maven-cache/action.yml, pull_request, true, true, true, false, true, false, false",
    ".github/actions/swift-packages/action.yml, pull_request, false, true, true, true, false, true, true",
    ".github/actions/swift-packages/action.yml CHANGELOG.md, pull_request, false, true, true, true, false, true, true",
    ".github/actions/swift-packages/action.yml, push, true, true, true, true, false, true, true",
    ".github/actions/incus/action.yml, pull_request, true, true, false, false, false, false, false",
    "sail-core/src/test/java/ATest.java, pull_request, true, true, false, false, false, false, false",
    ".github/workflows/ci.yml, pull_request, true, true, false, false, false, false, false",
    "README.md, pull_request, true, true, false, false, false, false, false",
    "clients/SailApp/App.swift README.md, pull_request, true, true, true, true, false, false, false",
    "ci/changes, pull_request, true, true, true, true, false, true, true",
    "clients/SailApp/App.swift, push, true, true, true, true, false, false, false",
    "sail-core/src/main/java/A.java, push, true, true, true, true, true, false, false",
    "sail-core/src/main/java/A.java clients/SailKit/Tests/Goldens/http/a.json, pull_request, true, true, true, true, true, true, true",
    "sail-core/src/main/java/A.java clients/SailApp/App.swift, pull_request, true, true, true, true, true, false, false",
    "sail-core/src/test/java/ATest.java, push, true, true, false, false, false, false, false",
    "sail-core/src/main/java/A.java, workflow_dispatch, true, true, true, true, true, true, true"
  })
  void aChangeRunsTheLanesThatReadWhatItTouched(
      String paths,
      String event,
      String ci,
      String terminal,
      String clients,
      String mac,
      String sail,
      String kit,
      String phone)
      throws Exception {
    for (var path : paths.split(" ")) {
      write(path, "changed\n");
    }
    commit();

    assertEquals(
        List.of(
            "clients=" + clients,
            "mac=" + mac,
            "sail=" + sail,
            "kit=" + kit,
            "phone=" + phone,
            "ci=" + ci,
            "terminal=" + terminal),
        lanes(event, base));
  }

  @Test
  void aFileMovedFromAJavaModuleIntoTheAppRunsCi() throws Exception {
    git("mv", "sail-core/src/main/java/A.java", "clients/SailApp/A.java");
    commit();

    assertEquals(
        List.of(
            "clients=true",
            "mac=true",
            "sail=true",
            "kit=false",
            "phone=false",
            "ci=true",
            "terminal=true"),
        lanes("pull_request", base));
  }

  @ParameterizedTest(
      name = "{0} deleted: ci={1}, terminal={2}, clients={3}, mac={4}, sail={5}, kit={6}")
  @CsvSource({
    "sail-core/src/main/java/A.java, true, true, true, false, true, false",
    "clients/SailKit/Kit.swift, false, true, true, true, false, true",
    "clients/SailApp/App.swift, false, false, true, true, false, false"
  })
  void aDeletedFileRunsTheLanesThatReadIt(
      String path, String ci, String terminal, String clients, String mac, String sail, String kit)
      throws Exception {
    git("rm", "-q", path);
    commit();

    assertEquals(
        List.of(
            "clients=" + clients,
            "mac=" + mac,
            "sail=" + sail,
            "kit=" + kit,
            "phone=" + kit,
            "ci=" + ci,
            "terminal=" + terminal),
        lanes("pull_request", base));
  }

  @Test
  void anEmptyChangeRunsEveryLane() throws Exception {
    commit();

    assertEquals(EVERY_LANE, lanes("pull_request", base));
  }

  @Test
  void aBaseThatCannotBeDiffedRunsEveryLane() throws Exception {
    write("clients/SailApp/App.swift", "changed\n");
    commit();

    assertEquals(EVERY_LANE, lanes("pull_request", "0000000000000000000000000000000000000000"));
    assertEquals(EVERY_LANE, lanes("pull_request", ""));
  }

  @Test
  void clientsCallsTheDarwinSailWorkflowWhichAlsoRunsOnAPushToMainAndAloneSavesTheBinary()
      throws Exception {
    var clients = Files.readString(ROOT.resolve(".github/workflows/clients.yml"));
    var darwinSail = Files.readString(ROOT.resolve(".github/workflows/darwin-sail.yml"));

    assertTrue(
        clients.contains(
            "    uses: ./.github/workflows/darwin-sail.yml\n    with:\n      artifact: true\n"),
        clients);
    assertFalse(clients.contains("darwin-sail-"), clients);
    assertFalse(clients.contains("actions/cache/save"), clients);
    assertTrue(darwinSail.contains("  workflow_call:\n"), darwinSail);
    assertTrue(darwinSail.contains("  push:\n    branches:\n      - main\n"), darwinSail);
    assertTrue(
        darwinSail.contains(
            "  group: darwin-sail-${{ inputs.artifact && github.run_id || github.ref }}\n"
                + "  cancel-in-progress: false\n"),
        darwinSail);
    assertTrue(
        darwinSail.contains(
            "        if: needs.host-lookup.outputs.hit != 'true' && github.event_name == 'push' &&"
                + " github.ref == 'refs/heads/main'\n"),
        darwinSail);
    assertEquals(
        1L, darwinSail.lines().filter(line -> line.contains("actions/cache/save@")).count());
    assertTrue(
        darwinSail.contains(
            "      runner: ${{ inputs.artifact && 'macos-15' || env.DARWIN_SAIL_RUNNER }}\n"),
        darwinSail);
  }

  private List<String> lanes(String event, String from) throws Exception {
    return run(List.of("bash", SCRIPT.toString(), event, from)).lines().toList();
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
    return run(command);
  }

  private String run(List<String> command) throws Exception {
    var builder = new ProcessBuilder(command).directory(repo.toFile());
    builder.environment().put("GIT_CONFIG_GLOBAL", "/dev/null");
    builder.environment().put("GIT_CONFIG_NOSYSTEM", "1");
    var ran = Child.run(builder);
    assertEquals(0, ran.exit(), String.join(" ", command) + " failed: " + ran.stderr());
    return ran.stdout();
  }
}
