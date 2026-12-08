/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;

import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.regex.Pattern;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * {@code ci/check}'s split of the tests over CI's shards, in a repository holding the script, a few
 * test classes and their recorded seconds, with {@code mvn} and {@code gh} replaced by scripts that
 * say what they were asked; the tests it picks for what a clone changed against its main; and over
 * this repository itself, whose every IT class and every test of a split one is in exactly one
 * shard.
 */
class CiCheckTest {

  private static final Path ROOT = Path.of("..").toAbsolutePath().normalize();
  private static final int SHARDS = 16;
  private static final Pattern TEST_ANNOTATION =
      Pattern.compile(
          "(?m)^\\s*@(Test|ParameterizedTest|RepeatedTest|TestFactory|TestTemplate)\\b");
  private static final String HEAVY =
      """
      class HeavyIT {
        @Test
        void slow() {}

        @Test
        void quick(
            @TempDir Path dir) {}

        @ParameterizedTest
        @ValueSource(ints = {1, 2})
        void middle(int count) {}
      }
      """;
  private static final String SAID =
      """
      #!/usr/bin/env bash
      echo "$(basename "$0") $*" >> "$(dirname "$0")/../said"
      """;
  private static final String GH =
      """
      #!/usr/bin/env bash
      here=$(dirname "$0")
      if [[ $1 == run ]]; then
        cat "$here/jobs"
      else
        cat "$here/logs/$(basename "$(dirname "$2")")"
      fi
      """;

  private record Ran(int exit, String out, String err) {}

  @TempDir Path repo;

  @BeforeEach
  void aRepositoryHoldingTheScript() throws Exception {
    write("ci/check", Files.readString(ROOT.resolve("ci/check")));
    write("ci/test-seconds", "");
  }

  @Test
  void anItClassIsInOneShardAndOneTooLongForAShardGoesByItsTests() throws Exception {
    write("sail-infra/src/test/java/a/HeavyIT.java", HEAVY);
    write("sail-infra/src/test/java/a/MidIT.java", "class MidIT {}\n");
    write("sail-infra/src/test/java/a/LightIT.java", "class LightIT {}\n");
    write("sail-infra/src/test/java/a/LeftOutIT.java", "class LeftOutIT {}\n");
    write(
        "sail-infra/src/test/java/a/AbstractScenarioIT.java",
        "abstract class AbstractScenarioIT {\n  @Test\n  void scenario() {}\n}\n");
    write(
        "sail-infra/src/test/java/a/InheritedIT.java",
        "class InheritedIT extends AbstractScenarioIT {}\n");
    write(
        "sail-infra/src/test/java/a/SharedIT.java",
        "class SharedIT {\n  @BeforeAll\n  static void once() {}\n\n  @Test\n  void one() {}\n}\n");
    write(
        "ci/test-seconds",
        "130 HeavyIT\n70 HeavyIT#slow\n40 HeavyIT#middle\n200 InheritedIT\n50 MidIT\n150 SharedIT\n");

    assertEquals("InheritedIT", shard(repo, 1, 4, "LeftOutIT"));
    assertEquals("SharedIT", shard(repo, 2, 4, "LeftOutIT"));
    assertEquals("HeavyIT#slow+middle", shard(repo, 3, 4, "LeftOutIT"));
    assertEquals("MidIT,HeavyIT#quick,LightIT", shard(repo, 4, 4, "LeftOutIT"));
    assertEquals(new Ran(0, "HeavyIT#slow+middle\n", ""), check("methods", "HeavyIT", "1", "2"));
  }

  @Test
  void thisRepositorysShardsHoldEveryItClassAndEveryTestOfASplitOneOnce() throws Exception {
    var whole = new ArrayList<String>();
    var split = new TreeMap<String, List<String>>();
    for (var index = 1; index <= SHARDS; index++) {
      for (var member : shard(ROOT, index, SHARDS).split(",")) {
        var parts = member.split("#");
        if (parts.length == 1) {
          whole.add(member);
        } else {
          split
              .computeIfAbsent(parts[0], name -> new ArrayList<>())
              .addAll(List.of(parts[1].split("\\+")));
        }
      }
    }

    var sources = itSources();
    var held = new TreeSet<>(whole);
    held.addAll(split.keySet());
    assertEquals(sources.keySet(), held);
    assertEquals(sources.size(), whole.size() + split.size(), "an IT class is in two shards");
    assertFalse(split.isEmpty(), "no IT class is split by its tests");
    for (var tests : split.entrySet()) {
      assertEquals(
          TEST_ANNOTATION.matcher(sources.get(tests.getKey())).results().count(),
          tests.getValue().size(),
          tests.getKey());
      assertEquals(tests.getValue().size(), new TreeSet<>(tests.getValue()).size(), tests.getKey());
    }
  }

  @Test
  void aUnitShardRunsItsShareOfEveryClassSurefirePicksAndLeavesItsCoverageUnjudged()
      throws Exception {
    for (var name :
        List.of("ATest", "BTest", "CTests", "DTestCase", "TestSupport", "EIT", "Fake")) {
      write("sail-infra/src/test/java/a/" + name + ".java", "class " + name + " {}\n");
    }
    write("architecture/src/test/java/a/RulesTest.java", "class RulesTest {}\n");
    write("ci/test-seconds", "5 ATest\n3 BTest\n2 RulesTest\n");
    executable("bin/mvn", SAID);
    executable("ci/exclusions", SAID);

    assertEquals(new Ran(0, "", ""), check("unit", "sail-infra", "--shard", "1", "2", "abc123"));
    assertEquals(new Ran(0, "", ""), check("unit", "sail-infra", "--shard", "2", "2"));

    var install =
        "mvn -B -q install -pl sail-core,sail-harness -am -DskipTests -Djacoco.skip=true"
            + " -Dspotless.check.skip=true -Dcpd.skip=true -Dpmd.failOnViolation=false\n";
    var duplication = "mvn -B pmd:aggregate-cpd@cpd pmd:aggregate-cpd-check@cpd-check\n";
    assertEquals(
        "exclusions abc123\n"
            + install
            + "mvn -B verify -pl sail-infra,architecture -Dtest=ATest,CTests,TestSupport"
            + " -Dsurefire.failIfNoSpecifiedTests=false -Djacoco.destFile=target/jacoco-shard-1.exec\n"
            + duplication
            + "exclusions \n"
            + install
            + "mvn -B verify -pl sail-infra,architecture -Dtest=BTest,RulesTest,DTestCase"
            + " -Dsurefire.failIfNoSpecifiedTests=false -Djacoco.destFile=target/jacoco-shard-2.exec\n"
            + duplication,
        Files.readString(repo.resolve("said")));
  }

  @Test
  void aUnitShardThatHoldsNoClassIsRefusedBeforeMavenRunsThemAll() throws Exception {
    write("sail-core/src/test/java/a/ATest.java", "class ATest {}\n");
    executable("bin/mvn", SAID);

    assertEquals(
        new Ran(1, "", "ci/check: shard 2 of 2 of sail-core holds no test class.\n"),
        check("unit", "sail-core", "--shard", "2", "2"));
    assertFalse(Files.exists(repo.resolve("said")));
  }

  @Test
  void theCoverageGateIsJudgedOverEveryShardsData() throws Exception {
    write("sail-infra/target/classes/A.class", "");
    write("sail-infra/target/jacoco-shard-1.exec", "one");
    write("sail-infra/target/jacoco-shard-2.exec", "two");
    executable("bin/mvn", SAID);

    assertEquals(new Ran(0, "", ""), check("coverage", "sail-infra"));
    assertEquals("onetwo", Files.readString(repo.resolve("sail-infra/target/jacoco.exec")));
    assertEquals(
        "mvn -B -pl sail-infra jacoco:report@report jacoco:check@coverage-check\n",
        Files.readString(repo.resolve("said")));
  }

  @Test
  void theCoverageGateIsRefusedWithNoClassesOrNoShardsDataToJudge() throws Exception {
    var refused =
        new Ran(
            1,
            "",
            "ci/check: sail-infra/target holds no classes or no shard's coverage"
                + " (jacoco-shard-*.exec), so there is nothing to judge.\n");
    executable("bin/mvn", SAID);

    write("sail-infra/target/jacoco-shard-1.exec", "one");
    assertEquals(refused, check("coverage", "sail-infra"));

    Files.delete(repo.resolve("sail-infra/target/jacoco-shard-1.exec"));
    write("sail-infra/target/classes/A.class", "");
    assertEquals(refused, check("coverage", "sail-infra"));
    assertFalse(Files.exists(repo.resolve("said")));
  }

  @Test
  void aShardsTestTimeIsPrintedByTestAndSaysNoMoreWithinItsShare() throws Exception {
    report(
        "HeavyIT",
        testcase("slow", "HeavyIT", "150.25") + testcase("quick(Path)", "HeavyIT", "50"));
    report("LightIT", testcase("only", "LightIT", "9.5"));

    assertEquals(
        new Ran(
            0,
            """
            test-seconds 150.25 HeavyIT#slow
            test-seconds 50 HeavyIT#quick
            test-seconds 9.5 LightIT#only
            This shard ran 209 s of tests; one shard is meant to take 210 s at most.
            """,
            ""),
        check("shard-time"));
  }

  @Test
  void aShardOverItsShareWarnsTheRunNamingTheClassThatWeighsMostAndFailsNothing() throws Exception {
    report(
        "HeavyIT",
        testcase("slow", "HeavyIT", "150.25") + testcase("quick(Path)", "HeavyIT", "50"));
    report("LightIT", testcase("only", "LightIT", "11"));

    assertEquals(
        new Ran(
            0,
            """
            test-seconds 150.25 HeavyIT#slow
            test-seconds 50 HeavyIT#quick
            test-seconds 11 LightIT#only
            This shard ran 211 s of tests; one shard is meant to take 210 s at most.
            ::warning title=An incus shard ran over its share::This shard ran 211 s of tests, over\
             the 210 s one shard is meant to take. HeavyIT weighs most in it, 200 s. Rewrite\
             ci/test-seconds from a run whose tests passed (ci/check seconds RUN): the shards\
             balance again, and a class over 120 s runs by its tests. If each shard is that full,\
             add a shard in ci.yml.
            """,
            ""),
        check("shard-time"));
  }

  @Test
  void theSecondsAreRewrittenFromARunsUnitAndIncusShards() throws Exception {
    executable("bin/gh", GH);
    write(
        "bin/jobs",
        """
        11 Incus-backed integration tests (shard 1 of 2)
        12 Incus-backed integration tests (shard 2 of 2)
        13 Unit tests (sail-infra, ubuntu-24.04, shard 1 of 2)
        14 Unit tests (sail-infra, macos-15)
        15 Multi-node control-plane integration tests
        """);
    write(
        "bin/logs/11",
        elapsed("100.2", "a.HeavyIT")
            + elapsed("3.2", "a.LightIT")
            + "2026-12-07T02:38:31.1Z test-seconds 60.5 HeavyIT#slow\n"
            + "2026-12-07T02:38:31.1Z test-seconds 39.7 HeavyIT#quick\n"
            + "2026-12-07T02:38:31.1Z test-seconds 3.2 LightIT#only\n"
            + "\n");
    write(
        "bin/logs/12",
        elapsed("60.5", "a.HeavyIT")
            + "2026-12-07T02:38:31.1Z test-seconds 30.25 HeavyIT#middle\n"
            + "2026-12-07T02:38:31.1Z test-seconds 30.25 HeavyIT#middle\n");
    write(
        "bin/logs/13",
        elapsed("12.01", "a.b.SlowTest")
            + elapsed("1.0", "a.EvenTest")
            + elapsed("0.4", "a.QuickTest"));
    write("bin/logs/14", elapsed("99", "a.b.SlowTest"));
    write("bin/logs/15", elapsed("0.1", "a.LightIT"));

    assertEquals(new Ran(0, "", ""), check("seconds", "47736701024"));
    assertEquals(
        """
        161 HeavyIT
        61 HeavyIT#middle
        40 HeavyIT#quick
        61 HeavyIT#slow
        4 LightIT
        13 SlowTest
        """,
        Files.readString(repo.resolve("ci/test-seconds")));
  }

  @Test
  void aRunWithNoShardsTimeIsRefusedAndTheSecondsStayAsTheyWere() throws Exception {
    executable("bin/gh", GH);
    write("bin/jobs", "15 Multi-node control-plane integration tests\n");
    write("bin/logs/15", elapsed("0.1", "a.LightIT"));
    write("ci/test-seconds", "4 LightIT\n");

    assertEquals(
        new Ran(
            1,
            "",
            "ci/check: run 7 holds no test time of a sail-infra unit shard or an incus shard.\n"),
        check("seconds", "7"));
    assertEquals("4 LightIT\n", Files.readString(repo.resolve("ci/test-seconds")));
  }

  @Test
  void aChangedTestThatSortsLastAndIsNoUnitTestLeavesTheChangedClassesTestsToRun()
      throws Exception {
    aCloneWhoseMainIsItsOnlyCommit();
    write("sail-core/src/main/java/a/Foo.java", "class Foo {}\n");
    write("sail-core/src/test/java/a/BarTest.java", "class BarTest {}\n");
    write("sail-infra/src/test/java/a/WorkspaceIT.java", "class WorkspaceIT {}\n");
    executable("bin/mvn", SAID);
    executable("ci/rules", SAID);

    assertEquals(new Ran(0, "Testing: BarTest,Foo*Test\n", ""), check());
    assertEquals(
        "rules check\n"
            + "mvn -B -q spotless:apply\n"
            + "mvn -B test -Dtest=BarTest,Foo*Test -Dsurefire.failIfNoSpecifiedTests=false"
            + " -Djacoco.skip=true\n",
        Files.readString(repo.resolve("said")));
  }

  @Test
  void aChangeOfOnlyTestsThatAreNoUnitTestsHasNothingToTest() throws Exception {
    aCloneWhoseMainIsItsOnlyCommit();
    write("sail-infra/src/test/java/a/WorkspaceIT.java", "class WorkspaceIT {}\n");
    executable("bin/mvn", SAID);
    executable("ci/rules", SAID);

    assertEquals(
        new Ran(0, "ci/check: no Java class changed against origin/main; nothing to test.\n", ""),
        check());
  }

  @Test
  void theForksAPersonNamesReachEveryMavenRun() throws Exception {
    write("sail-infra/target/classes/A.class", "");
    write("sail-infra/target/jacoco-shard-1.exec", "one");
    executable("bin/mvn", SAID);

    assertEquals(
        new Ran(0, "", ""), run(repo, Map.of("SAIL_TEST_FORKS", "4"), "coverage", "sail-infra"));
    assertEquals(
        "mvn -Dsail.test.forks=4 -B -pl sail-infra jacoco:report@report"
            + " jacoco:check@coverage-check\n",
        Files.readString(repo.resolve("said")));
  }

  private void aCloneWhoseMainIsItsOnlyCommit() throws Exception {
    git("init", "-q");
    git(
        "-c",
        "user.name=CI",
        "-c",
        "user.email=ci@example.com",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "main");
    git("update-ref", "refs/remotes/origin/main", "HEAD");
  }

  private void git(String... arguments) throws Exception {
    var command = new ArrayList<>(List.of("git"));
    command.addAll(List.of(arguments));
    var builder = new ProcessBuilder(command).directory(repo.toFile());
    builder.environment().put("GIT_CONFIG_GLOBAL", "/dev/null");
    builder.environment().put("GIT_CONFIG_NOSYSTEM", "1");
    var ran = Child.run(builder);
    assertEquals(0, ran.exit(), String.join(" ", command) + " failed: " + ran.stderr());
  }

  private static TreeMap<String, String> itSources() throws IOException {
    var sources = new TreeMap<String, String>();
    try (var modules = Files.newDirectoryStream(ROOT, "sail-*")) {
      for (var module : modules) {
        try (var files = Files.walk(module.resolve("src/test/java"))) {
          for (var file : files.filter(path -> path.toString().endsWith("IT.java")).toList()) {
            var source = Files.readString(file);
            if (!source.contains("abstract class ")) {
              sources.put(file.getFileName().toString().replace(".java", ""), source);
            }
          }
        }
      }
    }
    return sources;
  }

  private static String testcase(String name, String type, String seconds) {
    return "  <testcase name=\"%s\" classname=\"a.%s\" time=\"%s\">\n    <system-out/>\n  </testcase>\n"
        .formatted(name, type, seconds);
  }

  private static String elapsed(String seconds, String type) {
    return "2026-12-07T02:38:31.1Z [INFO] Tests run: 2, Failures: 0, Errors: 0, Skipped: 0,"
        + " Time elapsed: %s s -- in %s\n".formatted(seconds, type);
  }

  private void report(String type, String testcases) throws IOException {
    write(
        "sail-infra/target/failsafe-reports/TEST-a." + type + ".xml",
        "<testsuite name=\"a." + type + "\" time=\"1\">\n" + testcases + "</testsuite>\n");
  }

  private void executable(String path, String script) throws IOException {
    write(path, script);
    Files.setPosixFilePermissions(repo.resolve(path), PosixFilePermissions.fromString("rwxr-xr-x"));
  }

  private void write(String path, String content) throws IOException {
    var file = repo.resolve(path);
    Files.createDirectories(file.getParent());
    Files.writeString(file, content);
  }

  private static String shard(Path in, int index, int count, String... leftOut)
      throws IOException, InterruptedException {
    var command = new ArrayList<>(List.of("shard", String.valueOf(index), String.valueOf(count)));
    command.addAll(List.of(leftOut));
    var ran = run(in, command.toArray(String[]::new));
    assertEquals(0, ran.exit(), ran.err());
    return ran.out().strip();
  }

  private Ran check(String... arguments) throws IOException, InterruptedException {
    return run(repo, arguments);
  }

  private static Ran run(Path in, String... arguments) throws IOException, InterruptedException {
    return run(in, Map.of(), arguments);
  }

  private static Ran run(Path in, Map<String, String> environment, String... arguments)
      throws IOException, InterruptedException {
    var command = new ArrayList<>(List.of("bash", in.resolve("ci/check").toString()));
    command.addAll(List.of(arguments));
    var builder = new ProcessBuilder(command);
    builder.environment().remove("SAIL_TEST_FORKS");
    builder.environment().putAll(environment);
    builder
        .environment()
        .merge("PATH", in.resolve("bin").toString(), (path, bin) -> bin + ":" + path);
    var ran = Child.run(builder);
    return new Ran(ran.exit(), ran.stdout(), ran.stderr());
  }
}
