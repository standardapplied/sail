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
import java.nio.file.attribute.PosixFilePermissions;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

/**
 * {@code ci/blacksmith}, the runner rotation and spend summary over GitHub's REST API, run against
 * stand-in {@code gh} and {@code date} scripts on {@code PATH}, plus the wiring of {@code
 * darwin-sail.yml} and {@code clients.yml}. Runs on Linux where GNU {@code timeout} is installed,
 * as in CI.
 */
@EnabledOnOs(OS.LINUX)
class CiBlacksmithTest {

  private static final Path ROOT = Path.of("..").toAbsolutePath().normalize();
  private static final Path SCRIPT = ROOT.resolve("ci/blacksmith");
  private static final String REPO = "standardapplied/sail";
  private static final String TODAY = "2026-04-15";
  private static final String PAID_LABEL = "blacksmith-6vcpu-macos-15";
  private static final String FREE_LABEL = "macos-15";
  private static final List<String> PAID = List.of("runner=" + PAID_LABEL, "minutes=15");
  private static final List<String> FREE = List.of("runner=" + FREE_LABEL, "minutes=30");

  private static final String FAKE_GH =
      """
      #!/usr/bin/env bash
      set -euo pipefail
      root=$(dirname "$0")/..
      printf '%s\\n' "$*" >> "$root/gh.log"
      [[ ${1:-} == api && $# == 2 ]] || { echo "unexpected gh args: $*" >&2; exit 9; }
      key=$(printf '%s' "$2" | tr '/?=&%' '_____')
      if [[ -f "$root/fail/$key" ]]; then
        exit 1
      fi
      if [[ -f "$root/api/$key" ]]; then
        cat "$root/api/$key"
        exit 0
      fi
      echo "no fixture for $2" >&2
      exit 1
      """;

  private static final String FAKE_DATE =
      """
      #!/usr/bin/env bash
      set -euo pipefail
      [[ $* == "-u +%F" ]] || { echo "unexpected date args: $*" >&2; exit 9; }
      echo 2026-04-15
      """;

  @TempDir Path folder;

  @BeforeEach
  void setUpStandIns() throws Exception {
    writeExecutable("bin/gh", FAKE_GH);
    writeExecutable("bin/date", FAKE_DATE);
  }

  @Test
  void underBudgetSaysThePaidRunnerAndItsMinutes() throws Exception {
    stubRuns(
        "darwin-sail.yml",
        runsJson(run(101, "completed"), run(102, "completed"), run(200, "in_progress")));
    stubJobs(101, jobsJson(completedJob(PAID_LABEL, "01:00:00", "01:12:00")));
    stubJobs(102, jobsJson(completedJob(PAID_LABEL, "02:00:00", "02:08:00")));
    stubJobs(200, jobsJson());

    var ended = runRunner("200", Map.of());

    assertEquals(PAID, ended.stdout().lines().toList());
    assertEquals(
        "ci/blacksmith: 160 of 500 cents spent today (UTC) in 20 minutes; this job may take 20"
            + " more minutes (160 cents): blacksmith-6vcpu-macos-15 builds it.\n",
        ended.stderr());
  }

  @Test
  void exactlyTheBudgetIsAllowedAndOneCentOverIsNot() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(101, "completed"), run(200, "in_progress")));
    stubJobs(101, jobsJson(completedJob(PAID_LABEL, "01:00:00", "01:10:00")));
    stubJobs(200, jobsJson());

    var exact = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "240"));
    var oneOver = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "239"));

    assertEquals(PAID, exact.stdout().lines().toList());
    assertEquals(FREE, oneOver.stdout().lines().toList());
  }

  @Test
  void finishedJobsRoundUpPerJobAndOneThatNeverStartedCostsNone() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(101, "completed"), run(200, "in_progress")));
    stubJobs(
        101,
        jobsJson(
            completedJob(PAID_LABEL, "01:00:00", "01:00:01"),
            completedJob(PAID_LABEL, "01:01:00", "01:02:00"),
            completedJob(PAID_LABEL, "01:03:00", "01:04:01"),
            completedJob(PAID_LABEL, "01:05:00", "01:05:00"),
            completedJob(PAID_LABEL, "01:06:01", "01:06:00")));
    stubJobs(200, jobsJson());

    var ended = runRunner("200", Map.of());

    assertEquals(PAID, ended.stdout().lines().toList());
    assertEquals(
        "ci/blacksmith: 32 of 500 cents spent today (UTC) in 4 minutes; this job may take 20"
            + " more minutes (160 cents): blacksmith-6vcpu-macos-15 builds it.\n",
        ended.stderr());
  }

  @Test
  void anotherUnfinishedRunIsChargedThePaidMinutesOnTopOfItsFinishedJobs() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(199, "in_progress"), run(200, "in_progress")));
    stubJobs(199, jobsJson(completedJob(PAID_LABEL, "01:00:00", "01:10:00")));
    stubJobs(200, jobsJson());

    var atCeiling = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "400"));
    var oneUnder = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "399"));

    assertEquals(PAID, atCeiling.stdout().lines().toList());
    assertEquals(FREE, oneUnder.stdout().lines().toList());
    assertEquals(
        "ci/blacksmith: 240 of 399 cents spent today (UTC) in 30 minutes (10 finished, 20"
            + " reserved for 1 running); this job may take 20 more minutes (160 cents): GitHub's"
            + " macos-15 builds it.\n",
        oneUnder.stderr());
  }

  @Test
  void theAskingRunMissingFromTheListSaysTheFreeRunnerWithNoJobsCall() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(101, "completed")));

    var ended = runRunner("999", Map.of());

    assertEquals(FREE, ended.stdout().lines().toList());
    assertEquals(List.of("api " + runsPath("darwin-sail.yml")), ghLog());
  }

  @Test
  void aFailedApiCallSaysTheFreeRunner() throws Exception {
    failPath(runsPath("darwin-sail.yml"));

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());

    Files.delete(folder.resolve("fail").resolve(key(runsPath("darwin-sail.yml"))));
    stubRuns("darwin-sail.yml", runsJson(run(200, "in_progress")));
    failPath(jobsPath(200));

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());
  }

  @Test
  void anAnswerThatIsNotJsonSaysTheFreeRunner() throws Exception {
    stubRaw(runsPath("darwin-sail.yml"), "not json");

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());

    stubRuns("darwin-sail.yml", runsJson(run(200, "in_progress")));
    stubRaw(jobsPath(200), "<html>502 Bad Gateway</html>");

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());
  }

  @Test
  void aBlacksmithJobStillRunningInARunThatHasEndedSaysTheFreeRunner() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(101, "completed"), run(200, "in_progress")));
    stubJobs(101, jobsJson(inProgressJob(PAID_LABEL)));
    stubJobs(200, jobsJson());

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());
  }

  @Test
  void anEmptyAnswerSaysTheFreeRunner() throws Exception {
    stubRaw(runsPath("darwin-sail.yml"), "");
    stubJobs(200, jobsJson());

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());

    stubRuns("darwin-sail.yml", runsJson(run(200, "in_progress")));
    stubRaw(jobsPath(200), "");

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());
  }

  @Test
  void aFullPageOfHundredRunsSaysTheFreeRunner() throws Exception {
    var entries = new String[100];
    for (var i = 0; i < 100; i++) {
      entries[i] = run(200 + i, "completed");
    }
    var page = "{\"total_count\":100,\"workflow_runs\":[" + String.join(",", entries) + "]}";
    stubRuns("darwin-sail.yml", page);

    var ended = runRunner("200", Map.of());

    assertEquals(FREE, ended.stdout().lines().toList());
    assertEquals(List.of("api " + runsPath("darwin-sail.yml")), ghLog());
  }

  @Test
  void aJobsAnswerCutShortSaysTheFreeRunner() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(200, "in_progress")));
    var job = completedJob(FREE_LABEL, "01:00:00", "01:01:00");
    stubRaw(jobsPath(200), "{\"total_count\":2,\"jobs\":[" + job + "]}");

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "blacksmith-4vcpu-ubuntu-2404",
        "blacksmith-8vcpu-macos-15",
        "blacksmith-6vcpu-macos-"
      })
  void aBlacksmithLabelOfUnknownPriceSaysTheFreeRunner(String label) throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(101, "completed"), run(200, "in_progress")));
    stubJobs(101, jobsJson(completedJob(label, "01:00:00", "01:01:00")));
    stubJobs(200, jobsJson());

    assertEquals(FREE, runRunner("200", Map.of()).stdout().lines().toList());
  }

  @Test
  void budgetVariableControlsTheCeilingAndSwitchesBlacksmithOff() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(101, "completed"), run(200, "in_progress")));
    stubJobs(101, jobsJson(completedJob(PAID_LABEL, "01:00:00", "01:05:00")));
    stubJobs(200, jobsJson());

    var empty = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", ""));
    var atLower = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "200"));
    var overLower = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "199"));
    assertEquals(PAID, empty.stdout().lines().toList());
    assertEquals(PAID, atLower.stdout().lines().toList());
    assertEquals(FREE, overLower.stdout().lines().toList());

    clearLog();
    var off = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "0"));
    assertEquals(FREE, off.stdout().lines().toList());
    assertEquals(List.of(), ghLog());

    var above = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "501"));
    assertEquals(FREE, above.stdout().lines().toList());
    assertTrue(above.stderr().contains("no whole number from 0 to 500"), above.stderr());

    var word = runRunner("200", Map.of("BLACKSMITH_CENTS_A_DAY", "off"));
    assertEquals(FREE, word.stdout().lines().toList());
    assertTrue(word.stderr().contains("no whole number from 0 to 500"), word.stderr());
    assertEquals(List.of(), ghLog());
  }

  @Test
  void githubLabelledJobsCostNothing() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(101, "completed"), run(200, "in_progress")));
    stubJobs(
        101,
        jobsJson(
            completedJob("ubuntu-24.04", "01:00:00", "02:00:00"),
            completedJob(FREE_LABEL, "02:00:00", "03:00:00")));
    stubJobs(200, jobsJson());

    var ended = runRunner("200", Map.of());

    assertEquals(PAID, ended.stdout().lines().toList());
    assertEquals(
        "ci/blacksmith: 0 of 500 cents spent today (UTC) in 0 minutes; this job may take 20 more"
            + " minutes (160 cents): blacksmith-6vcpu-macos-15 builds it.\n",
        ended.stderr());
  }

  @Test
  void theRunsAskedForAreTodaysUtcOfTheTwoWorkflowFiles() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(200, "in_progress")));
    stubJobs(200, jobsJson());

    assertEquals(PAID, runRunner("200", Map.of()).stdout().lines().toList());
    assertEquals(List.of("api " + runsPath("darwin-sail.yml"), "api " + jobsPath(200)), ghLog());
  }

  @Test
  void wrongArgumentsOrMissingEnvironmentExitTwo() throws Exception {
    var env = Map.of("GITHUB_REPOSITORY", REPO, "GITHUB_RUN_ID", "200");
    assertExitTwo(List.of(), env);
    assertExitTwo(List.of("unknown"), env);
    assertExitTwo(List.of("runner", PAID_LABEL, "15", FREE_LABEL), env);
    assertExitTwo(List.of("runner", "macos-15", "15", FREE_LABEL, "30"), env);
    assertExitTwo(List.of("runner", "blacksmith-4vcpu-ubuntu-2404", "15", FREE_LABEL, "30"), env);
    assertExitTwo(List.of("runner", PAID_LABEL, "0", FREE_LABEL, "30"), env);
    assertExitTwo(List.of("runner", PAID_LABEL, "15", FREE_LABEL, "0"), env);
    assertExitTwo(List.of("runner", PAID_LABEL, "abc", FREE_LABEL, "30"), env);
    assertExitTwo(
        List.of("runner", PAID_LABEL, "15", FREE_LABEL, "30"), Map.of("GITHUB_RUN_ID", "200"));
    assertExitTwo(
        List.of("runner", PAID_LABEL, "15", FREE_LABEL, "30"), Map.of("GITHUB_REPOSITORY", REPO));
    assertExitTwo(List.of("summary", "extra"), env);
  }

  @Test
  void summaryPrintsThisRunAndTodaysFinishedTotalsWithoutReservations() throws Exception {
    stubRuns(
        "darwin-sail.yml",
        runsJson(run(200, "in_progress"), run(201, "in_progress"), run(199, "completed")));
    stubJobs(200, jobsJson(completedJob(PAID_LABEL, "05:00:00", "05:01:30")));
    stubJobs(199, jobsJson(completedJob(PAID_LABEL, "03:00:00", "03:27:00")));
    stubJobs(201, jobsJson(inProgressJob(PAID_LABEL)));

    var ended = runSummary("200", Map.of());

    assertEquals(
        "Blacksmith built in this run for 2 minutes ($0.16 at $0.08 a minute). Today (UTC): 29"
            + " minutes, $2.32 of $5.00.\n",
        ended.stdout());
    assertEquals(
        List.of(
            "api " + jobsPath(200),
            "api " + runsPath("darwin-sail.yml"),
            "api " + jobsPath(200),
            "api " + jobsPath(201),
            "api " + jobsPath(199)),
        ghLog());
  }

  @Test
  void summaryPrintsNothingWhenThisRunUsedNoBlacksmith() throws Exception {
    stubJobs(
        200,
        jobsJson(
            completedJob("ubuntu-24.04", "05:00:00", "05:01:00"),
            completedJob(FREE_LABEL, "05:01:00", "05:05:00")));

    var ended = runSummary("200", Map.of());

    assertEquals("", ended.stdout());
    assertEquals(List.of("api " + jobsPath(200)), ghLog());
  }

  @Test
  void summarySaysWhenTheDayCannotBeRead() throws Exception {
    stubJobs(200, jobsJson(completedJob(PAID_LABEL, "05:00:00", "05:01:30")));
    failPath(runsPath("darwin-sail.yml"));

    var ended = runSummary("200", Map.of());

    assertEquals(
        "Blacksmith built in this run for 2 minutes ($0.16 at $0.08 a minute). Today (UTC): could"
            + " not be read.\n",
        ended.stdout());
  }

  @Test
  void aRunAfterItsFirstAttemptSaysTheFreeRunnerAndAsksNothing() throws Exception {
    stubRuns("darwin-sail.yml", runsJson(run(200, "in_progress")));
    stubJobs(200, jobsJson());

    var ended = runRunner("200", Map.of("GITHUB_RUN_ATTEMPT", "2"));

    assertEquals(FREE, ended.stdout().lines().toList());
    assertEquals(List.of(), ghLog());
  }

  @Test
  void theDarwinSailAloneTakesItsRunnerAndTimeoutFromCiBlacksmithAndOnlyOnAFirstAttempt()
      throws Exception {
    var darwinSail = Files.readString(ROOT.resolve(".github/workflows/darwin-sail.yml"));
    var release = Files.readString(ROOT.resolve(".github/workflows/release.yml"));
    var clients = Files.readString(ROOT.resolve(".github/workflows/clients.yml"));

    assertTrue(
        darwinSail.contains(
            "run: ci/blacksmith runner \"blacksmith-6vcpu-$DARWIN_SAIL_MACOS\" 10"
                + " \"$DARWIN_SAIL_MACOS\" 30 >> \"$GITHUB_OUTPUT\"\n"),
        darwinSail);
    assertTrue(
        darwinSail.contains(
            "runs-on: ${{ github.run_attempt == 1 && needs.host-lookup.outputs.runner ||"
                + " needs.host-lookup.outputs.macos }}\n"),
        darwinSail);
    assertTrue(
        darwinSail.contains(
            "timeout-minutes: ${{ github.run_attempt == 1 &&"
                + " fromJSON(needs.host-lookup.outputs.minutes || '30') || 30 }}\n"),
        darwinSail);
    assertTrue(darwinSail.contains("DARWIN_SAIL_MACOS: macos-15\n"), darwinSail);
    assertEquals(1L, darwinSail.lines().filter(line -> line.contains("blacksmith-6vcpu-")).count());
    assertFalse(release.contains("blacksmith-6vcpu-"), release);
    assertFalse(release.contains("ci/blacksmith"), release);
    assertTrue(
        clients.contains(
            "    permissions:\n      actions: read\n      contents: read\n"
                + "    uses: ./.github/workflows/darwin-sail.yml\n"),
        clients);
    assertFalse(clients.contains("blacksmith-6vcpu-"), clients);
  }

  private Child.Ended runRunner(String runId, Map<String, String> extraEnv) throws Exception {
    var env = new HashMap<String, String>();
    env.put("GITHUB_REPOSITORY", REPO);
    env.put("GITHUB_RUN_ID", runId);
    env.putAll(extraEnv);
    var ended = run(List.of("runner", PAID_LABEL, "15", FREE_LABEL, "30"), env);
    assertEquals(0, ended.exit(), ended.stderr());
    return ended;
  }

  private Child.Ended runSummary(String runId, Map<String, String> extraEnv) throws Exception {
    var env = new HashMap<String, String>();
    env.put("GITHUB_REPOSITORY", REPO);
    env.put("GITHUB_RUN_ID", runId);
    env.putAll(extraEnv);
    var ended = run(List.of("summary"), env);
    assertEquals(0, ended.exit(), ended.stderr());
    return ended;
  }

  private void assertExitTwo(List<String> args, Map<String, String> env) throws Exception {
    var ended = run(args, env);
    assertEquals(2, ended.exit(), ended.stderr());
    assertEquals("", ended.stdout());
    assertTrue(ended.stderr().contains("usage:"), ended.stderr());
  }

  private Child.Ended run(List<String> args, Map<String, String> env) throws Exception {
    var command = new ArrayList<String>();
    command.add("bash");
    command.add(SCRIPT.toString());
    command.addAll(args);
    var builder = new ProcessBuilder(command).directory(folder.toFile());
    var environment = builder.environment();
    environment.remove("GITHUB_REPOSITORY");
    environment.remove("GITHUB_RUN_ID");
    environment.remove("BLACKSMITH_CENTS_A_DAY");
    environment.remove("GITHUB_RUN_ATTEMPT");
    environment.put("PATH", folder.resolve("bin") + ":" + System.getenv("PATH"));
    environment.putAll(env);
    return Child.run(builder, "", Child.PATIENCE);
  }

  private void writeExecutable(String relative, String content) throws IOException {
    var file = folder.resolve(relative);
    Files.createDirectories(file.getParent());
    Files.writeString(file, content);
    Files.setPosixFilePermissions(file, PosixFilePermissions.fromString("rwxr-xr-x"));
  }

  private void stubRuns(String workflow, String json) throws IOException {
    stubRaw(runsPath(workflow), json);
  }

  private void stubJobs(int runId, String json) throws IOException {
    stubRaw(jobsPath(runId), json);
  }

  private void stubRaw(String path, String content) throws IOException {
    var file = folder.resolve("api").resolve(key(path));
    Files.createDirectories(file.getParent());
    Files.writeString(file, content);
  }

  private void failPath(String path) throws IOException {
    var file = folder.resolve("fail").resolve(key(path));
    Files.createDirectories(file.getParent());
    Files.writeString(file, "fail\n");
  }

  private List<String> ghLog() throws IOException {
    var log = folder.resolve("gh.log");
    return Files.exists(log) ? Files.readAllLines(log) : List.of();
  }

  private void clearLog() throws IOException {
    Files.deleteIfExists(folder.resolve("gh.log"));
  }

  private static String runsPath(String workflow) {
    return "repos/"
        + REPO
        + "/actions/workflows/"
        + workflow
        + "/runs?created=%3E%3D"
        + TODAY
        + "&per_page=100";
  }

  private static String jobsPath(int runId) {
    return "repos/" + REPO + "/actions/runs/" + runId + "/jobs?filter=all&per_page=100";
  }

  private static String key(String path) {
    return path.replaceAll("[/?=&%]", "_");
  }

  private static String runsJson(String... runs) {
    return "{\"total_count\":"
        + runs.length
        + ",\"workflow_runs\":["
        + String.join(",", runs)
        + "]}";
  }

  private static String run(int id, String status) {
    return "{\"id\":" + id + ",\"status\":\"" + status + "\"}";
  }

  private static String jobsJson(String... jobs) {
    return "{\"total_count\":" + jobs.length + ",\"jobs\":[" + String.join(",", jobs) + "]}";
  }

  private static String completedJob(String label, String startTime, String endTime) {
    return "{\"status\":\"completed\",\"labels\":[\""
        + label
        + "\"],\"started_at\":\""
        + TODAY
        + "T"
        + startTime
        + "Z\",\"completed_at\":\""
        + TODAY
        + "T"
        + endTime
        + "Z\"}";
  }

  private static String inProgressJob(String label) {
    return "{\"status\":\"in_progress\",\"labels\":[\""
        + label
        + "\"],\"started_at\":\""
        + TODAY
        + "T05:00:00Z\",\"completed_at\":null}";
  }
}
