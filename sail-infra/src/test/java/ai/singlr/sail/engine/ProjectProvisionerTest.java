/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.ssh.SshPublicKey;
import ai.singlr.sail.ssh.TestSshKeys;
import ai.singlr.sail.webauthn.Hashes;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicReference;
import java.util.regex.Pattern;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ProjectProvisionerTest {

  /** No token for {@code config}'s repos, checked as an apply checks them, none asking. */
  private static CheckedTokens none(ProjectDefinition config) {
    return ProjectApplierTest.tokens(config.repos(), Map.of());
  }

  @TempDir Path tempDir;

  private static ProjectDefinition fullConfig() {
    return new ProjectDefinition(
        "acme-health",
        "Acme Health Platform",
        new ProjectDefinition.Resources(4, "12GB", "150GB"),
        "ubuntu/24.04",
        List.of("postgresql-client-16"),
        new ProjectDefinition.Runtimes(25, "22", null, null),
        null,
        Map.of(
            "postgres",
            new ProjectDefinition.Service("postgres:16", List.of(5432), Map.of(), null, null)),
        Map.of("app", new ProjectDefinition.Process("java -jar app.jar", ".", null, Map.of())),
        new ProjectDefinition.Agent("claude-code", true, "sail/", null, Map.of(), null, null),
        null);
  }

  private static final LocalIdentity.GitIdentity GIT =
      new LocalIdentity.GitIdentity("Acme Eng", "eng@acme.com");

  private static final SshPublicKey WORKSTATION_KEY =
      SshPublicKey.parse(TestSshKeys.ed25519("workstation", "uday@laptop"));

  private static ProjectDefinition minimalConfig() {
    return new ProjectDefinition(
        "simple",
        "Simple project",
        new ProjectDefinition.Resources(2, "4GB", "50GB"),
        "ubuntu/24.04",
        null,
        null,
        null,
        null,
        null,
        null,
        null);
  }

  private static ProjectDefinition minimalConfigWith(ProjectDefinition.Runtimes runtimes) {
    var config = minimalConfig();
    return new ProjectDefinition(
        config.name(),
        config.description(),
        config.resources(),
        config.image(),
        null,
        runtimes,
        null,
        null,
        null,
        null,
        null);
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> errorOf(Map<String, Object> state) {
    return (Map<String, Object>) state.get("error");
  }

  /** Records what each {@code incus file push} wrote, by destination, and answers as its script. */
  private static final class PushRecordingShell implements ShellExec {
    final ScriptedShellExecutor script;
    final Map<String, String> pushed = new LinkedHashMap<>();

    PushRecordingShell(ScriptedShellExecutor script) {
      this.script = script;
    }

    @Override
    public Result exec(List<String> command) throws IOException {
      return exec(command, null, Duration.ZERO);
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout) throws IOException {
      if (command.size() > 3 && command.subList(0, 3).equals(List.of("incus", "file", "push"))) {
        pushed.put(command.getLast(), Files.readString(Path.of(command.get(command.size() - 2))));
      }
      return script.exec(command, workDir, timeout);
    }

    @Override
    public boolean isDryRun() {
      return false;
    }
  }

  /**
   * Keeps every key {@code incus config set} stores, keyed "{@code <container> <key>}", and answers
   * {@code incus config get} from it as Incus would: an unset {@code user.*} key reads empty, any
   * other unset key reads from the script.
   */
  private static final class ConfigRecordingShell implements ShellExec {
    final ShellExec script;
    final Map<String, String> config = new LinkedHashMap<>();

    ConfigRecordingShell(ShellExec script) {
      this.script = script;
    }

    @Override
    public Result exec(List<String> command)
        throws IOException, InterruptedException, TimeoutException {
      return exec(command, null, Duration.ZERO);
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout)
        throws IOException, InterruptedException, TimeoutException {
      var result = script.exec(command, workDir, timeout);
      if (command.size() == 5 && command.subList(0, 3).equals(List.of("incus", "config", "get"))) {
        var key = command.get(3) + " " + command.get(4);
        if (config.containsKey(key)) {
          return new Result(0, config.get(key) + "\n", "");
        }
        return command.get(4).startsWith("user.") ? new Result(0, "\n", "") : result;
      }
      if (result.ok()
          && command.size() > 4
          && command.subList(0, 3).equals(List.of("incus", "config", "set"))) {
        for (var pair : command.subList(4, command.size())) {
          var key = command.get(3) + " " + pair.substring(0, pair.indexOf('='));
          var value = pair.substring(pair.indexOf('=') + 1);
          if (value.isEmpty()) {
            config.remove(key);
          } else {
            config.put(key, value);
          }
        }
      }
      return result;
    }

    @Override
    public boolean isDryRun() {
      return false;
    }
  }

  private static HostYaml hostYaml() {
    return new HostYaml(
        "zfs",
        "devpool",
        "/dev/sdb",
        "incusbr0",
        "singlr-base",
        "ubuntu/24.04",
        "6.3",
        null,
        "2026-02-18T00:00:00Z");
  }

  /**
   * Shell that succeeds for all 18 provisioning steps. Patterns must match the command strings
   * generated by ProjectProvisioner for fullConfig(). Steps 11-13 (git, maven, repos) are
   * auto-skipped because fullConfig() has null git/repos/maven. Step 16 (agent tools) is
   * auto-skipped because fullConfig() has install=null.
   */
  private ScriptedShellExecutor allSuccessShell() {
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onFail("incus info acme-health", "not found")
        .onOk("incus launch")
        .onOk("ip -4 addr show")
        .onFail("id dev", "no such user")
        .onOk("id -u dev", "1000")
        .onOk("useradd")
        .onFail("which podman", "")
        .onFail("test -f /etc/profile.d/testcontainers.sh", "")
        .onFail("dpkg -s temurin-25-jdk", "not installed")
        .onOk("echo $VERSION_CODENAME", "noble")
        .onFail("node --version", "not found")
        .onFail("podman container inspect", "no such container")
        .onFail("crontab -l", "no crontab for dev")
        .onOk("mktemp", "/tmp/sail-crontab.test123\n");
  }

  /** Shell for minimalConfig — no runtimes, no services, no ssh block, no git/repos. */
  private ScriptedShellExecutor minimalSuccessShell() {
    return minimalSuccessShell(new ScriptedShellExecutor(new ShellExec.Result(0, "", "")));
  }

  /** As {@link #minimalSuccessShell()}, after what {@code first} already answers. */
  private ScriptedShellExecutor minimalSuccessShell(ScriptedShellExecutor first) {
    return first
        .onFail("incus info simple", "not found")
        .onOk("incus launch")
        .onOk("ip -4 addr show")
        .onFail("id dev", "no such user")
        .onOk("id -u dev", "1000")
        .onOk("useradd")
        .onFail("which podman", "")
        .onFail("test -f /etc/profile.d/testcontainers.sh", "")
        .onFail("crontab -l", "no crontab for dev")
        .onOk("mktemp", "/tmp/sail-crontab.test123\n");
  }

  private ProvisionTracker<ProjectPhase> tracker() {
    return new ProvisionTracker<>(
        ProjectPhase.class, tempDir.resolve("provision-state.yaml"), false);
  }

  private ProvisionTracker<ProjectPhase> dryRunTracker() {
    return new ProvisionTracker<>(
        ProjectPhase.class, tempDir.resolve("provision-state.yaml"), true);
  }

  @Test
  void fullProvisionCompletesAllSteps() throws Exception {
    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertEquals(36, steps.size());
    assertTrue(steps.stream().anyMatch(s -> s.contains("done:1/")));
    assertTrue(steps.stream().anyMatch(s -> s.contains("done:20/")));
  }

  /**
   * Each step a provision reports is named, by the names a template's build sends, for the phase it
   * reports: a step starts at the phase the run resumes from and is done or skipped once that phase
   * is recorded, so every one of the 20 is the phase at its number and step 14 is the clone.
   */
  @Test
  void eachStepAProvisionReportsIsNamedForThePhaseItRecords() throws Exception {
    var tracker = tracker();
    var named = new ArrayList<String>();
    var listener =
        new ProvisionListener() {
          @Override
          public void onStep(int step, int total, String description) {
            named(step, "starts", tracker.resumePoint());
          }

          @Override
          public void onStepDone(int step, int total, String detail) {
            named(step, "done", recorded());
          }

          @Override
          public void onStepSkipped(int step, int total, String detail) {
            named(step, "skipped", recorded());
          }

          private Optional<ProjectPhase> recorded() {
            return Optional.ofNullable(tracker.currentState().completedPhase())
                .map(ProjectPhase::valueOf);
          }

          private void named(int step, String event, Optional<ProjectPhase> phase) {
            named.add(
                step
                    + " "
                    + event
                    + " "
                    + TemplateBuild.STEP_NAMES.get(step - 1)
                    + (phase
                            .map(ProjectProvisionerTest::named)
                            .orElse("")
                            .equals(TemplateBuild.STEP_NAMES.get(step - 1))
                        ? ""
                        : " but records " + phase));
          }
        };

    new ProjectProvisioner(
            allSuccessShell(), tracker, listener, Optional.empty(), OperatorCommand.PLAIN)
        .provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertEquals(List.of(), named.stream().filter(line -> line.contains(" but ")).toList());
    assertTrue(
        named.stream().anyMatch(line -> line.startsWith("14 ") && line.endsWith(" repos_cloned")),
        named.toString());
    assertEquals(
        TemplateBuild.STEPS - 1,
        named.stream().map(line -> line.split(" ")[0]).distinct().count(),
        "every phase is a step");
  }

  private static String named(ProjectPhase phase) {
    return phase.name().toLowerCase(Locale.ROOT);
  }

  @Test
  void aTemplateIsProvisionedIntoItsOwnInstanceOnItsPoolAndTheProjectsContainerIsNeverNamed()
      throws Exception {
    var script = minimalSuccessShell().onFail("incus info simple--tmpl", "not found");
    var shell = new PushRecordingShell(script);
    var provisioner =
        new ProjectProvisioner(
            shell, tracker(), ProvisionListener.NOOP, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(
        new ProjectProvisioner.Instance(
            "simple--tmpl", Optional.of("tank"), Map.of("user.sail.template.of", "simple")),
        minimalConfig(),
        hostYaml(),
        none(minimalConfig()),
        GIT,
        null);

    assertTrue(
        script
            .arguments()
            .contains(
                List.of(
                    "incus",
                    "launch",
                    "ubuntu-24.04",
                    "simple--tmpl",
                    "--profile",
                    "singlr-base",
                    "--storage",
                    "tank",
                    "-c",
                    "user.sail.template.of=simple")),
        String.join("\n", script.invocations()));
    assertEquals(
        List.of(),
        script.arguments().stream()
            .map(argv -> argv.indexOf("--") < 0 ? argv : argv.subList(0, argv.indexOf("--")))
            .filter(
                target ->
                    target.stream().anyMatch(w -> w.equals("simple") || w.startsWith("simple/")))
            .toList());
    assertTrue(
        shell.pushed.get("simple--tmpl/etc/sail/project.yaml").startsWith("name: simple\n"),
        "the template records the project it is, whatever it is named");
    assertTrue(
        script
            .invocations()
            .contains(
                "incus config set simple--tmpl user.sail.inputs="
                    + ProjectProvisioner.inputs(minimalConfig(), Optional.empty())));
  }

  @Test
  void aDryRunPreviewsEveryStepAndWritesNoState() throws Exception {
    var tracker = dryRunTracker();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            new ShellExecutor(true),
            tracker,
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(tracker.isComplete());
    assertTrue(steps.contains("done:6/20:Created user dev (uid 1000)"));
    assertFalse(Files.exists(tempDir.resolve("provision-state.yaml")));
  }

  @Test
  void nullListenerDoesNotThrow() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    assertDoesNotThrow(
        () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
  }

  @Test
  void aFinishedRunRecordsItsInputsOnTheContainerAndRemovesItsProgress() throws Exception {
    var shell = allSuccessShell();
    var stateFile = tempDir.resolve("provision-state.yaml");
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(
        shell
            .invocations()
            .contains(
                "incus config set acme-health user.sail.inputs="
                    + ProjectProvisioner.inputs(fullConfig(), Optional.empty())));
    assertTrue(tracker.isComplete());
    assertFalse(Files.exists(stateFile));
  }

  @Test
  void aFailureToRecordTheInputsFailsTheLastStep() throws Exception {
    var shell =
        allSuccessShell()
            .onFail(
                "incus config set acme-health user.sail.inputs="
                    + ProjectProvisioner.inputs(fullConfig(), Optional.empty()),
                "denied");
    var stateFile = tempDir.resolve("provision-state.yaml");
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var thrown =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));

    assertEquals("Failed to record the provisioned definition: denied", thrown.getMessage());
    assertEquals("SKILLS_INSTALLED", YamlUtil.parseFile(stateFile).get("completed_phase"));
  }

  @Test
  void theInputsAContainerRecordsAreReadFromTheContainer() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus config get web user.sail.inputs", "abc123\n")
            .onOk("incus config get legacy user.sail.inputs", "\n")
            .onFail("incus config get gone user.sail.inputs", "Instance not found");

    assertEquals(Optional.of("abc123"), ProjectProvisioner.provisionedInputs(shell, "web"));
    assertEquals(Optional.empty(), ProjectProvisioner.provisionedInputs(shell, "legacy"));
    assertEquals(Optional.empty(), ProjectProvisioner.provisionedInputs(shell, "gone"));
  }

  @Test
  void aDryRunResetOfStaleProgressPreviewsEveryStepAndKeepsTheFile() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var setupTracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    setupTracker.load(ProjectProvisioner.inputs(minimalConfig(), Optional.empty()));
    setupTracker.advance(ProjectPhase.SSH_CONFIGURED);
    var before = Files.readString(stateFile);
    var tracker = dryRunTracker();
    tracker.load(ProjectProvisioner.inputs(minimalConfig(), Optional.empty()));
    tracker.reset();

    var steps = new ArrayList<String>();
    new ProjectProvisioner(
            new ShellExecutor(true),
            tracker,
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN)
        .provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertEquals("step:1/20:Launching container simple...", steps.getFirst());
    assertTrue(steps.contains("done:6/20:Created user dev (uid 1000)"), steps.toString());
    assertEquals(before, Files.readString(stateFile));
  }

  @Test
  void resumeFromNetworkReadySkipsFirstThreeSteps() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var setupTracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    setupTracker.load(ProjectProvisioner.inputs(fullConfig(), Optional.empty()));
    setupTracker.advance(ProjectPhase.RESOURCE_LIMITS_SET);

    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    var provisioner =
        new ProjectProvisioner(
            shell, tracker, new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertEquals(33, steps.size());
    assertTrue(steps.get(0).contains("skipped:1/"));
    assertTrue(steps.get(1).contains("skipped:2/"));
    assertTrue(steps.get(2).contains("skipped:3/"));
    assertTrue(steps.get(3).contains("step:4/"));
  }

  /**
   * A run that resumes skips the steps done, but waits for the container's network again before the
   * next: the container may have been started again since (a restart of sail-api cut a template's
   * build short, and its cleanup stopped it), and a step that downloads would otherwise meet no
   * network.
   */
  @Test
  void resumeFromPackagesSkipsTheStepsDoneButWaitsForTheNetworkAgain() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var setupTracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    setupTracker.load(ProjectProvisioner.inputs(fullConfig(), Optional.empty()));
    setupTracker.advance(ProjectPhase.PACKAGES_INSTALLED);

    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    var provisioner =
        new ProjectProvisioner(
            shell, tracker, new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertEquals(32, steps.size());
    assertTrue(steps.get(0).contains("skipped:1/"));
    assertTrue(steps.get(2).contains("skipped:3/"));
    assertTrue(steps.get(3).contains("step:4/"), steps.get(3));
    assertTrue(steps.get(4).contains("done:4/"), steps.get(4));
    assertTrue(steps.get(5).contains("skipped:5/"));
    assertTrue(steps.get(6).contains("step:6/"));
    var waited = indexOf(shell, "ip -4 addr show eth0 | grep -q inet");
    var finished = indexOf(shell, "dpkg --configure -a");
    var next = indexOf(shell, "id dev");
    assertTrue(waited >= 0 && waited < finished && finished < next, shell.invocations().toString());
    var finish = shell.invocations().get(finished);
    assertTrue(
        finish.contains("-eq 2") && finish.contains("seq 1 300"),
        "the finish asks again while dpkg's lock is held: " + finish);
    var lockWait = indexOf(shell, "/etc/apt/apt.conf.d/90sail-lock-wait");
    assertTrue(lockWait >= 0 && lockWait < next, "every apt call waits for dpkg's lock");
  }

  @Test
  void resumeFromSshConfiguredRunsNewSteps() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var setupTracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    setupTracker.load(ProjectProvisioner.inputs(fullConfig(), Optional.empty()));
    setupTracker.advance(ProjectPhase.SSH_CONFIGURED);

    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    var provisioner =
        new ProjectProvisioner(
            shell, tracker, new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertEquals(31, steps.size());
    assertTrue(steps.get(0).contains("skipped:1/"));
    assertTrue(steps.get(3).contains("step:4/"), steps.get(3));
    assertTrue(steps.get(6).contains("skipped:6/"));
    assertTrue(steps.get(7).contains("step:7/"));
  }

  /**
   * Every one of the nineteen steps is safe to run twice, as a resumed or repeated run runs it: a
   * whole run, then every step again from the first, against the same container, both finishing,
   * with no command that would ask on a terminal it has none of or collide with what the first run
   * left (a key file gpg would ask to overwrite, a link or directory that exists, a user made
   * twice, a line appended twice, a clone into a directory that exists).
   */
  @Test
  void everyStepRunsTwiceWithNothingThatAsksOrCollides() throws Exception {
    var config =
        new ProjectDefinition(
            "acme-health",
            "Acme Health Platform",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            List.of("postgresql-client-16"),
            new ProjectDefinition.Runtimes(25, "22", "3.9.9", null),
            List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "app", null)),
            fullConfig().services(),
            fullConfig().processes(),
            fullConfig().agent(),
            null);
    var shell =
        allSuccessShell()
            .onFail("test -d /home/dev/workspace/app", "")
            .onFail("/opt/maven/bin/mvn --version", "No such file");

    for (var run = 0; run < 2; run++) {
      var tracker = tracker();
      tracker.load(ProjectProvisioner.inputs(config, Optional.empty()));
      tracker.reset();
      new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN)
          .provision(config, hostYaml(), none(config), GIT, null);
      assertTrue(tracker.isComplete());
    }

    var unsafe = new ArrayList<String>();
    var calls = shell.invocations();
    for (var i = 0; i < calls.size(); i++) {
      var call = calls.get(i);
      if ((call.matches(".*\\| gpg .*") && !call.contains("gpg --batch --yes"))
          || call.matches(".*\\bln -s(?!f).*")
          || call.matches(".*\\bmkdir (?!-p).*")
          || call.contains(">>")
          || (call.contains("apt-get install") && !call.contains("-y"))
          || (call.contains("git clone") && !call.contains(ProjectProvisioner.PARTIAL))
          || (call.contains("useradd") && !calls.subList(0, i).contains(INCUS_ID_DEV))) {
        unsafe.add(call);
      }
    }
    assertEquals(List.of(), unsafe);
  }

  private static final String INCUS_ID_DEV = "incus exec acme-health -- id dev";

  /** A first run, which nothing cut short before it, has no packages to finish. */
  @Test
  void aFirstRunAsksDpkgToFinishNothing() throws Exception {
    var shell = allSuccessShell();
    var tracker = tracker();

    new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN)
        .provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertEquals(-1, indexOf(shell, "dpkg --configure -a"), shell.invocations().toString());
  }

  @Test
  void resumeFromCompleteSkipsAllSteps() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var setupTracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    setupTracker.load(ProjectProvisioner.inputs(fullConfig(), Optional.empty()));
    setupTracker.advance(ProjectPhase.COMPLETE);

    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var steps = new ArrayList<String>();
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    var provisioner =
        new ProjectProvisioner(
            shell, tracker, new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertEquals(20, steps.size());
    assertTrue(steps.stream().allMatch(s -> s.startsWith("skipped:")));
  }

  @Test
  void anInterruptedRunForAnotherDefinitionRestartsFromStepOne() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var setupTracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    setupTracker.load(ProjectProvisioner.inputs(minimalConfig(), Optional.empty()));
    setupTracker.advance(ProjectPhase.SSH_CONFIGURED);
    var edited = minimalConfigWith(new ProjectDefinition.Runtimes(25, null, null, null));

    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    new ProjectProvisioner(
            shell, tracker, new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN)
        .provision(edited, hostYaml(), none(edited), GIT, null);

    assertEquals("step:1/20:Launching container simple...", steps.getFirst());
    assertTrue(shell.invocations().contains("incus exec simple -- id dev"));
    assertTrue(shell.invocations().contains("incus exec simple -- useradd -m -s /bin/bash dev"));
    assertTrue(
        shell
            .invocations()
            .contains(
                "incus config set simple user.sail.inputs="
                    + ProjectProvisioner.inputs(edited, Optional.empty())));
  }

  @Test
  void aStateFileFromBeforeInputsWereRecordedRestartsFromStepOne() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    Files.writeString(
        stateFile,
        """
        completed_phase: SSH_CONFIGURED
        started_at: '2026-10-15T09:00:00Z'
        updated_at: '2026-10-15T09:05:00Z'
        error: null
        """);

    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    new ProjectProvisioner(
            shell, tracker, new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN)
        .provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertEquals("step:1/20:Launching container simple...", steps.getFirst());
    assertTrue(shell.invocations().contains("incus exec simple -- useradd -m -s /bin/bash dev"));
  }

  @Test
  void aRuntimeAddedToAnInterruptedRunsDefinitionIsInstalledAndTheRestIsAlreadyThere()
      throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var setupTracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    setupTracker.load(ProjectProvisioner.inputs(minimalConfig(), Optional.empty()));
    setupTracker.advance(ProjectPhase.MAVEN_INSTALLED);
    var withJdk = minimalConfigWith(new ProjectDefinition.Runtimes(25, null, null, null));

    var shell = provisionedSimpleShell().onFail("dpkg -s temurin-25-jdk", "not installed");
    var steps = new ArrayList<String>();
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    new ProjectProvisioner(
            shell, tracker, new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN)
        .provision(withJdk, hostYaml(), none(withJdk), GIT, null);

    var cmds = shell.invocations();
    assertTrue(cmds.contains("incus exec simple -- dpkg -s temurin-25-jdk"));
    assertTrue(cmds.stream().anyMatch(c -> c.endsWith("apt-get install -y -qq temurin-25-jdk")));
    assertTrue(
        cmds.stream()
            .anyMatch(
                c -> c.contains("gpg --batch --yes --dearmor -o /usr/share/keyrings/adoptium")),
        "a keyring a run cut short left is replaced, never asked about on a terminal it has none of");
    assertAlreadyProvisioned(steps, cmds);
    assertTrue(steps.contains("done:9/20:JDK 25 (Temurin)"), steps.toString());
  }

  @Test
  void aRuntimeAddedToAFinishedContainersDefinitionIsInstalledAndTheRestIsAlreadyThere()
      throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var withNode = minimalConfigWith(new ProjectDefinition.Runtimes(0, "22", null, null));

    var shell = provisionedSimpleShell().onFail("node --version", "not found");
    var steps = new ArrayList<String>();
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    new ProjectProvisioner(
            shell, tracker, new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN)
        .provision(withNode, hostYaml(), none(withNode), GIT, null);

    var cmds = shell.invocations();
    assertTrue(cmds.stream().anyMatch(c -> c.endsWith("apt-get install -y -qq nodejs")));
    assertAlreadyProvisioned(steps, cmds);
    assertTrue(steps.contains("done:10/20:Node.js 22"), steps.toString());
    assertTrue(
        cmds.contains(
            "incus config set simple user.sail.inputs="
                + ProjectProvisioner.inputs(withNode, Optional.empty())));
    assertFalse(Files.exists(stateFile));
  }

  @Test
  void anInterruptedRunVoidsTheFinishedRecordSoTheFinishedDefinitionIsProvisionedAgain()
      throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var finished = minimalConfig();
    var edited =
        new ProjectDefinition(
            finished.name(),
            finished.description(),
            finished.resources(),
            finished.image(),
            null,
            new ProjectDefinition.Runtimes(0, "22", null, null),
            null,
            null,
            null,
            null,
            null);
    var pushes =
        new PushRecordingShell(
            provisionedSimpleShell()
                .onFail("node --version", "not found")
                .onFail("apt-get install -y -qq nodejs", "E: Unable to locate package"));
    var shell = new ConfigRecordingShell(pushes);
    shell.config.put(
        "simple user.sail.inputs", ProjectProvisioner.inputs(finished, Optional.empty()));

    assertThrows(
        IOException.class,
        () ->
            new ProjectProvisioner(
                    shell,
                    new ProvisionTracker<>(ProjectPhase.class, stateFile, false),
                    null,
                    Optional.empty(),
                    OperatorCommand.PLAIN)
                .provision(edited, hostYaml(), none(edited), GIT, null));

    assertEquals("", pushes.pushed.get("simple/home/dev/.ssh/authorized_keys"));
    assertEquals(Optional.empty(), ProjectProvisioner.provisionedInputs(shell, "simple"));

    var steps = new ArrayList<String>();
    new ProjectProvisioner(
            shell,
            new ProvisionTracker<>(ProjectPhase.class, stateFile, false),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN)
        .provision(finished, hostYaml(), none(finished), GIT, null);

    assertEquals("step:1/20:Launching container simple...", steps.getFirst());
    assertEquals("", pushes.pushed.get("simple/home/dev/.ssh/authorized_keys"));
    assertEquals(
        Optional.of(ProjectProvisioner.inputs(finished, Optional.empty())),
        ProjectProvisioner.provisionedInputs(shell, "simple"));
  }

  @Test
  void aRecordThatCannotBeClearedFailsBeforeTheContainerIsChanged() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var shell =
        provisionedSimpleShell().onFail("incus config set simple user.sail.inputs=", "denied");
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);

    var failure =
        assertThrows(
            IOException.class,
            () ->
                new ProjectProvisioner(
                        shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN)
                    .provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null));

    assertEquals(
        "Failed to clear the record of the last provisioned definition: denied",
        failure.getMessage());
    assertEquals("incus config set simple user.sail.inputs=", shell.invocations().getLast());
    assertEquals("CONTAINER_LAUNCHED", YamlUtil.parseFile(stateFile).get("completed_phase"));
  }

  @Test
  void aRestartThatFailedAfterTheLimitsWereStoredIsRetried() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var script = provisionedSimpleShell().onceOnFail("incus restart simple", "shutdown timed out");
    var shell = new ConfigRecordingShell(script);
    shell.config.put("simple limits.cpu", "1");

    var failedRun = new ArrayList<String>();
    var failure =
        assertThrows(
            IOException.class,
            () ->
                new ProjectProvisioner(
                        shell,
                        new ProvisionTracker<>(ProjectPhase.class, stateFile, false),
                        new RecordingListener(failedRun),
                        Optional.empty(),
                        OperatorCommand.PLAIN)
                    .provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null));

    assertEquals(
        "Failed to restart container after config: shutdown timed out", failure.getMessage());
    assertEquals(
        List.of("step:3/20:Setting resource limits...", "failed"),
        failedRun.subList(failedRun.size() - 2, failedRun.size()));
    assertEquals("DISK_QUOTA_SET", YamlUtil.parseFile(stateFile).get("completed_phase"));
    assertEquals("2", shell.config.get("simple limits.cpu"));
    assertEquals("true", shell.config.get("simple user.sail.restart_pending"));

    var steps = new ArrayList<String>();
    new ProjectProvisioner(
            shell,
            new ProvisionTracker<>(ProjectPhase.class, stateFile, false),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN)
        .provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(steps.contains("done:3/20:Resources 2 CPU, 4GB RAM"), steps.toString());
    assertEquals(
        2, script.invocations().stream().filter(c -> c.equals("incus restart simple")).count());
    assertFalse(shell.config.containsKey("simple user.sail.restart_pending"));
  }

  @Test
  void aPendingRestartThatCannotBeClearedFailsTheStep() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var shell =
        new ConfigRecordingShell(
            provisionedSimpleShell()
                .onFail("incus config set simple user.sail.restart_pending=", "denied"));
    shell.config.put("simple limits.cpu", "1");

    var failure =
        assertThrows(
            IOException.class,
            () ->
                new ProjectProvisioner(
                        shell,
                        new ProvisionTracker<>(ProjectPhase.class, stateFile, false),
                        null,
                        Optional.empty(),
                        OperatorCommand.PLAIN)
                    .provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null));

    assertEquals("Failed to clear the pending restart: denied", failure.getMessage());
    assertEquals("DISK_QUOTA_SET", YamlUtil.parseFile(stateFile).get("completed_phase"));
    assertEquals("true", shell.config.get("simple user.sail.restart_pending"));
  }

  @Test
  void anApplyWritingWhileTheSweepRepointsTheMountWaitsForItThenSucceeds() throws Exception {
    var sweepInside = new CountDownLatch(1);
    var applying = new AtomicReference<Thread>();
    var incus =
        new SharedIncus(
            provisionedSimpleShell(),
            () -> {
              sweepInside.countDown();
              SharedIncus.awaitUntil(
                  () -> applying.get() != null && SharedIncus.parkedOrDone().test(applying.get()));
            },
            "simple");
    var sweep = new FutureTask<>(() -> ContainerSetupSweep.reconcile(incus, "simple"));
    var apply = new FutureTask<>(provision(incus, minimalConfig()));

    new Thread(sweep).start();
    assertTrue(sweepInside.await(10, TimeUnit.SECONDS), "the sweep never reached the device");
    applying.set(new Thread(apply));
    applying.get().start();

    assertTrue(sweep.get(), "the sweep re-pointed the mount");
    assertDoesNotThrow(() -> apply.get());
    assertEquals(
        List.of("remove simple", "add simple", "set simple", "set simple"), incus.writes());
  }

  @Test
  void anApplyAndTheSweepOnAnotherContainerNeitherWaits() throws Exception {
    var applying = new AtomicReference<Thread>();
    var incus =
        new SharedIncus(
            provisionedSimpleShell(),
            () ->
                SharedIncus.awaitUntil(
                    () ->
                        applying.get() != null
                            && applying.get().getState() == Thread.State.TERMINATED),
            "beta");
    var sweep = new FutureTask<>(() -> ContainerSetupSweep.reconcile(incus, "beta"));
    var apply = new FutureTask<>(provision(incus, minimalConfig()));
    applying.set(new Thread(apply));

    new Thread(sweep).start();
    applying.get().start();

    assertDoesNotThrow(() -> apply.get());
    assertTrue(sweep.get(), "the sweep finished once the apply had");
  }

  @Test
  void theSweepDoesNotWaitForAnApplysLongStep() throws Exception {
    var held = new StepHoldingShell(provisionedSimpleShell(), "dpkg -s temurin-25-jdk");
    var incus = new SharedIncus(held, () -> {}, "simple");
    var apply =
        new FutureTask<>(
            provision(
                incus, minimalConfigWith(new ProjectDefinition.Runtimes(25, null, null, null))));
    new Thread(apply).start();
    assertTrue(held.reached.await(10, TimeUnit.SECONDS), "the apply never reached its JDK step");

    var sweep = new FutureTask<>(() -> ContainerSetupSweep.reconcile(incus, "simple"));
    new Thread(sweep).start();

    assertTrue(sweep.get(10, TimeUnit.SECONDS), "the sweep reconciled during the JDK install");
    held.release.countDown();
    assertDoesNotThrow(() -> apply.get());
  }

  private Callable<Void> provision(ShellExec shell, ProjectDefinition config) {
    var tracker = tracker();
    return () -> {
      new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN)
          .provision(config, hostYaml(), none(config), GIT, null);
      return null;
    };
  }

  /**
   * Answers as its script, but holds the first command containing {@code pattern} until released.
   */
  private static final class StepHoldingShell implements ShellExec {
    final CountDownLatch reached = new CountDownLatch(1);
    final CountDownLatch release = new CountDownLatch(1);
    final ShellExec script;
    final String pattern;

    StepHoldingShell(ShellExec script, String pattern) {
      this.script = script;
      this.pattern = pattern;
    }

    @Override
    public Result exec(List<String> command)
        throws IOException, InterruptedException, TimeoutException {
      return exec(command, null, Duration.ZERO);
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout)
        throws IOException, InterruptedException, TimeoutException {
      if (String.join(" ", command).contains(pattern) && reached.getCount() > 0) {
        reached.countDown();
        assertTrue(release.await(10, TimeUnit.SECONDS), "the held step was never released");
      }
      return script.exec(command, workDir, timeout);
    }

    @Override
    public boolean isDryRun() {
      return false;
    }
  }

  /** A running {@code simple} whose user, limits, Podman and cron already exist. */
  private ScriptedShellExecutor provisionedSimpleShell() {
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onOk("incus info simple", "Name: simple\nStatus: RUNNING")
        .onOk("incus config get simple limits.cpu", "2\n")
        .onOk("incus config get simple limits.memory", "4GB\n")
        .onOk("incus config get simple security.nesting", "true\n")
        .onOk("incus config get simple raw.lxc", "lxc.apparmor.profile=unconfined\n")
        .onOk("id dev", "uid=1000(dev)")
        .onOk("id -u dev", "1000")
        .onOk("which podman", "/usr/bin/podman")
        .onOk("test -f /etc/profile.d/testcontainers.sh")
        .onOk("echo $VERSION_CODENAME", "noble")
        .onOk("crontab -l", "0 3 * * * /home/dev/.sail/bin/sail-prune.sh");
  }

  private static void assertAlreadyProvisioned(List<String> steps, List<String> cmds) {
    assertTrue(steps.contains("done:1/20:Container simple (already exists)"), steps.toString());
    assertTrue(
        steps.contains("done:3/20:Resources 2 CPU, 4GB RAM (already set)"), steps.toString());
    assertTrue(steps.contains("done:6/20:Created user dev (uid 1000)"), steps.toString());
    assertFalse(cmds.stream().anyMatch(c -> c.startsWith("incus launch")));
    assertFalse(cmds.stream().anyMatch(c -> c.startsWith("incus restart")));
    assertFalse(
        cmds.stream()
            .anyMatch(c -> c.startsWith("incus config set") && !c.contains("user.sail.inputs=")));
    assertFalse(cmds.stream().anyMatch(c -> c.contains("useradd")));
    assertFalse(cmds.stream().anyMatch(c -> c.endsWith("apt-get install -y -qq podman")));
  }

  @Test
  void launchFailureRecordsErrorInTracker() {
    var shell =
        new ScriptedShellExecutor()
            .onFail("incus info acme-health", "not found")
            .onFail("incus launch", "permission denied");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to launch container"));

    var state = tracker.currentState();
    assertNotNull(state.error());
    assertEquals("CONTAINER_LAUNCHED", state.error().failedPhase());
    assertTrue(state.error().message().contains("permission denied"));
  }

  @Test
  void installsSailMachineryOnlyAfterTheUserHomeExists() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(
            shell, tracker(), ProvisionListener.NOOP, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    var userCreated = firstIndexMatching(cmds, c -> c.contains("useradd"));
    var machinery =
        firstIndexMatching(cmds, c -> c.contains(IncusDeviceManager.EVENT_SOCKET_DEVICE));
    assertTrue(userCreated >= 0, "the dev user is created");
    assertTrue(machinery >= 0, "the sail machinery is installed");
    assertTrue(
        userCreated < machinery,
        "machinery installs into /home/dev only after the user (and its home) exists");
  }

  private static int firstIndexMatching(
      List<String> commands, java.util.function.Predicate<String> match) {
    return java.util.stream.IntStream.range(0, commands.size())
        .filter(i -> match.test(commands.get(i)))
        .findFirst()
        .orElse(-1);
  }

  @Test
  void existingContainerIsIdempotent() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus info acme-health", "Name: acme-health\nStatus: RUNNING")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(steps.stream().anyMatch(s -> s.contains("done:1/") && s.contains("already exists")));
    var cmds = shell.invocations();
    assertFalse(cmds.stream().anyMatch(c -> c.contains("incus launch")));
  }

  @Test
  void projectImageOverridesHostImage() throws Exception {
    var shell = allSuccessShell();
    var customConfig =
        new ProjectDefinition(
            "acme-health",
            "Acme Health",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/22.04",
            List.of("postgresql-client-16"),
            null,
            null,
            null,
            null,
            null,
            null);

    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);
    provisioner.provision(customConfig, hostYaml(), none(customConfig), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("incus launch ubuntu-22.04")),
        "Should use project image ubuntu-22.04, not host default");
  }

  /**
   * A project's own container is launched carrying its project's key, which tells it as its own.
   */
  @Test
  void aProjectsOwnContainerIsLaunchedCarryingItsProjectKey() throws Exception {
    var shell = minimalSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(
        shell
            .invocations()
            .contains(
                "incus launch ubuntu-24.04 simple --profile singlr-base -c user.sail.project=simple"),
        String.join("\n", shell.invocations()));
  }

  @Test
  void aLaunchFromAVirtualMachineImageIsRefusedNamingTheHostInitThatHealsIt() {
    var shell =
        minimalSuccessShell()
            .onOk(
                "incus image list local:",
                "[{\"fingerprint\":\"9cbfd6cffda6aa\",\"type\":\"virtual-machine\","
                    + "\"aliases\":[{\"name\":\"ubuntu-24.04\"}]}]");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    var failure =
        assertThrows(
            IOException.class,
            () ->
                provisioner.provision(
                    minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null));

    var said = assertInstanceOf(Remedied.class, failure);
    assertEquals(
        "This runner's image ubuntu-24.04 is the virtual-machine image 9cbfd6cffda6, which it"
            + " cannot run as a container.",
        said.reason());
    assertEquals(
        "Cache the container image in its place: sudo sail host init --storage zfs --pool devpool"
            + " --yes",
        OperatorCommand.SUDO.render(said.remedy()));
    assertTrue(shell.invocations().stream().noneMatch(c -> c.startsWith("incus launch")));
  }

  @Test
  void aProjectsOwnImageIsTheProjectsToChange() {
    assertEquals(
        "Give the project a container image.",
        ProjectProvisioner.healing("debian/12", hostYaml()).plain());
  }

  @Test
  void nullProjectImageFallsBackToHostImage() throws Exception {
    var shell = minimalSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("incus launch ubuntu-24.04")),
        "Should fall back to host image ubuntu/24.04 → ubuntu-24.04");
  }

  @Test
  void diskQuotaSetCorrectly() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("size=150GB")), "Should set disk quota to 150GB");
  }

  @Test
  void resourceLimitsSetCorrectly() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("limits.cpu=4") && c.contains("limits.memory=12GB")),
        "Should set CPU and memory limits");
  }

  @Test
  void diskQuotaFailureRecordsError() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onFail("incus config device override", "no such device");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to set disk quota"));
    assertEquals("DISK_QUOTA_SET", tracker.currentState().error().failedPhase());
  }

  @Test
  void resourceLimitsFailureRecordsError() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("incus config device override")
            .onFail("limits.cpu=", "limits not supported");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to set resource limits"));
    assertEquals("RESOURCE_LIMITS_SET", tracker.currentState().error().failedPhase());
  }

  @Test
  void networkTimeoutRecordsFailure() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onFail("ip -4 addr show", "");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("network did not come up"));
    assertEquals("NETWORK_READY", tracker.currentState().error().failedPhase());
  }

  @Test
  void packageInstallFailureRecordsError() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onOk("apt-get update")
            .onFail("apt-get install", "E: Unable to locate package");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to install packages"));
    assertEquals("PACKAGES_INSTALLED", tracker.currentState().error().failedPhase());
  }

  @Test
  void installPackagesIncludesBaselineAndUserPackages() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    var installCmd =
        cmds.stream().filter(c -> c.contains("apt-get install")).findFirst().orElseThrow();
    assertTrue(installCmd.contains("curl"));
    assertTrue(installCmd.contains("wget"));
    assertTrue(installCmd.contains("git"));
    assertTrue(installCmd.contains("sudo"));
    assertTrue(installCmd.contains("openssh-server"));
    assertTrue(installCmd.contains("gh"));
    assertTrue(installCmd.contains("ripgrep"));
    assertTrue(installCmd.contains("postgresql-client-16"));
  }

  @Test
  void sshConfigCreatesUserAndKeys() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(cmds.stream().anyMatch(c -> c.contains("useradd") && c.contains("dev")));
    assertTrue(cmds.stream().anyMatch(c -> c.contains("usermod") && c.contains("sudo")));
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains("--mode 0440")
                        && c.contains("sudoers")),
        "sudoers pushed with mode 0440");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("incus file push") && c.contains("authorized_keys")),
        "authorized_keys written via file push");
    assertTrue(cmds.stream().anyMatch(c -> c.contains("chmod 700")));
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains("--mode 0600")
                        && c.contains("authorized_keys")),
        "authorized_keys pushed with mode 0600");
    assertTrue(cmds.stream().anyMatch(c -> c.contains("chown") && c.contains("dev:dev")));
    assertTrue(cmds.stream().anyMatch(c -> c.contains("systemctl enable --now ssh")));
  }

  @Test
  void userCreateFailureRecordsError() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onFail("useradd", "useradd: permission denied");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to create user"));
    assertEquals("SSH_CONFIGURED", tracker.currentState().error().failedPhase());
  }

  @Test
  void everyContainerIsProvisionedForDev() throws Exception {
    var shell = new PushRecordingShell(minimalSuccessShell());
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(steps.contains("done:6/20:Created user dev (uid 1000)"), steps.toString());
    var cmds = shell.script.invocations();
    assertTrue(cmds.contains("incus exec simple -- useradd -m -s /bin/bash dev"), cmds.toString());
    assertTrue(cmds.contains("incus exec simple -- usermod -aG sudo dev"));
    assertTrue(cmds.contains("incus exec simple -- systemctl enable --now ssh"));
    assertTrue(cmds.contains("incus exec simple -- loginctl enable-linger dev"));
    assertTrue(cmds.stream().anyMatch(c -> c.contains("crontab -u dev /tmp/sail-crontab")));
    assertEquals("dev ALL=(ALL) NOPASSWD:ALL\n", shell.pushed.get("simple/etc/sudoers.d/dev"));
    assertEquals("", shell.pushed.get("simple/home/dev/.ssh/authorized_keys"));
  }

  @Test
  void aContainerTrustsTheBoxsWorkstationKeyAlone() throws Exception {
    var shell = new PushRecordingShell(minimalSuccessShell());

    new ProjectProvisioner(
            shell, tracker(), null, Optional.of(WORKSTATION_KEY), OperatorCommand.PLAIN)
        .provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertEquals(
        WORKSTATION_KEY.line() + "\n", shell.pushed.get("simple/home/dev/.ssh/authorized_keys"));
  }

  @Test
  void theWorkstationKeyIsAnInputSoRegisteringOrRevokingItProvisionsAgain() {
    var config = minimalConfig();
    var none = ProjectProvisioner.inputs(config, Optional.empty());
    var registered = ProjectProvisioner.inputs(config, Optional.of(WORKSTATION_KEY));
    var replaced =
        ProjectProvisioner.inputs(
            config, Optional.of(SshPublicKey.parse(TestSshKeys.ed25519("other", "other@laptop"))));

    assertEquals(
        HexFormat.of()
            .formatHex(
                Hashes.sha256(
                    ProjectDefinitionJson.write(config).getBytes(StandardCharsets.UTF_8))),
        none,
        "a box with no key keeps the digest its containers recorded");
    assertEquals(3, Set.of(none, registered, replaced).size());
    assertEquals(
        registered,
        ProjectProvisioner.inputs(
            config,
            Optional.of(
                SshPublicKey.parse(
                    WORKSTATION_KEY.type() + " " + WORKSTATION_KEY.blob() + " renamed"))),
        "a key is its fingerprint, whatever its comment");
  }

  @Test
  void aWorkstationKeyRegisteredAfterTheContainerExistsReachesItOnTheNextRun() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var config = minimalConfig();
    var pushes = new PushRecordingShell(provisionedSimpleShell());
    var shell = new ConfigRecordingShell(pushes);
    provisionedWith(shell, stateFile, config, Optional.empty(), new ArrayList<>());
    assertEquals("", pushes.pushed.get("simple/home/dev/.ssh/authorized_keys"));
    var steps = new ArrayList<String>();

    provisionedWith(shell, stateFile, config, Optional.of(WORKSTATION_KEY), steps);

    assertTrue(steps.contains("done:6/20:Created user dev (uid 1000)"), steps.toString());
    assertEquals(
        WORKSTATION_KEY.line() + "\n", pushes.pushed.get("simple/home/dev/.ssh/authorized_keys"));
    var recorded = ProjectProvisioner.provisionedInputs(shell, "simple");
    assertTrue(
        ProjectProvisioner.provisionedFrom(recorded, config, Optional.of(WORKSTATION_KEY)),
        "apply with the same key converges without a run");
    assertFalse(
        ProjectProvisioner.provisionedFrom(recorded, config, Optional.empty()),
        "apply after the key is revoked runs again");
  }

  private void provisionedWith(
      ShellExec shell,
      Path stateFile,
      ProjectDefinition config,
      Optional<SshPublicKey> workstationKey,
      List<String> steps)
      throws Exception {
    new ProjectProvisioner(
            shell,
            new ProvisionTracker<>(ProjectPhase.class, stateFile, false),
            new RecordingListener(steps),
            workstationKey,
            OperatorCommand.PLAIN)
        .provision(config, hostYaml(), none(config), GIT, null);
  }

  @Test
  void aContainerIsProvisionedFromItsRecordOnlyWithTheSameKey() {
    var config = minimalConfig();
    var withKey = Optional.of(ProjectProvisioner.inputs(config, Optional.of(WORKSTATION_KEY)));
    var withoutKey = Optional.of(ProjectProvisioner.inputs(config, Optional.empty()));

    assertTrue(ProjectProvisioner.provisionedFrom(withKey, config, Optional.of(WORKSTATION_KEY)));
    assertTrue(ProjectProvisioner.provisionedFrom(withoutKey, config, Optional.empty()));
    assertFalse(ProjectProvisioner.provisionedFrom(withKey, config, Optional.empty()));
    assertFalse(
        ProjectProvisioner.provisionedFrom(withoutKey, config, Optional.of(WORKSTATION_KEY)));
    assertFalse(ProjectProvisioner.provisionedFrom(Optional.empty(), config, Optional.empty()));
  }

  @Test
  void aDevAtAnotherUidFailsStepSixAndKeepsTheWatermarkBeforeIt() throws Exception {
    var stateFile = tempDir.resolve("provision-state.yaml");
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info simple", "not found")
            .onOk("id dev", "uid=1001(dev)")
            .onOk("id -u dev", "1001\n");
    var tracker = new ProvisionTracker<>(ProjectPhase.class, stateFile, false);
    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var failure =
        assertThrows(
            IOException.class,
            () ->
                provisioner.provision(
                    minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null));

    var expected =
        "User 'dev' in simple has uid 1001, but sail runs every agent, shell and hook as uid 1000."
            + " The image 'ubuntu/24.04' has another user at uid 1000; use an image without one"
            + " (ubuntu/24.04 has only 'ubuntu', which sail removes), then run 'sail project"
            + " destroy simple' and 'sail project apply simple'.";
    assertEquals(expected, failure.getMessage());
    var persisted = YamlUtil.parseFile(stateFile);
    assertEquals("PACKAGES_INSTALLED", persisted.get("completed_phase"));
    assertEquals("SSH_CONFIGURED", errorOf(persisted).get("failed_phase"));
    assertEquals(expected, errorOf(persisted).get("message"));
    assertFalse(shell.invocations().stream().anyMatch(c -> c.contains("usermod")));
  }

  @Test
  void aDevThatCannotBeLookedUpFailsStepSix() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info simple", "not found")
            .onFail("id dev", "no such user")
            .onFail("id -u dev", "id: 'dev': no such user");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    var failure =
        assertThrows(
            IOException.class,
            () ->
                provisioner.provision(
                    minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null));

    assertEquals(
        "Failed to look up user 'dev' in simple: id: 'dev': no such user", failure.getMessage());
  }

  @Test
  void anExistingDevGetsExactlyTheWorkstationKeyWhichMayBeNone() throws Exception {
    var shell =
        new PushRecordingShell(
            minimalSuccessShell().onOk("id dev", "uid=1000(dev)").onOk("id -u dev", "1000"));
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertEquals("", shell.pushed.get("simple/home/dev/.ssh/authorized_keys"));
    assertFalse(shell.script.invocations().stream().anyMatch(c -> c.contains("useradd")));
  }

  @Test
  void existingUserNotRecreated() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onOk("id dev", "uid=1000(dev)")
            .onOk("id -u dev", "1000")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertFalse(cmds.stream().anyMatch(c -> c.contains("useradd")));
    assertTrue(steps.contains("done:6/20:Created user dev (uid 1000)"), steps.toString());
  }

  @Test
  void aNewUserWithAnEmptyKeyListGetsAnEmptyAuthorizedKeys() throws Exception {
    var configWithEmptyKeys =
        new ProjectDefinition(
            "acme-health",
            "Acme Health",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            List.of("postgresql-client-16"),
            null,
            null,
            null,
            null,
            null,
            null);
    var script =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("crontab -l", "no crontab");
    var shell = new PushRecordingShell(script);
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(configWithEmptyKeys, hostYaml(), none(configWithEmptyKeys), GIT, null);

    var cmds = script.invocations();
    assertTrue(cmds.stream().anyMatch(c -> c.contains("useradd")));
    assertEquals("", shell.pushed.get("acme-health/home/dev/.ssh/authorized_keys"));
  }

  @Test
  void aNewUserWithNoKeyListGetsAnEmptyAuthorizedKeys() throws Exception {
    var configWithNullKeys =
        new ProjectDefinition(
            "acme-health",
            "Acme Health",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            null,
            null,
            null,
            null,
            null,
            null,
            null);
    var script =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("crontab -l", "no crontab");
    var shell = new PushRecordingShell(script);
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(configWithNullKeys, hostYaml(), none(configWithNullKeys), GIT, null);

    assertEquals("", shell.pushed.get("acme-health/home/dev/.ssh/authorized_keys"));
  }

  @Test
  void podmanInstalledAndSocketEnabled() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("apt-get install") && c.contains("podman")),
        "Should install podman via apt");
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains("--mode 0644")
                        && c.contains("01-unqualified.conf")),
        "Should push registries config with mode 0644");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("loginctl enable-linger dev")),
        "Should enable linger for dev user");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("systemctl --user enable --now podman.socket")),
        "Should enable podman socket");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("systemctl --user enable podman-restart")),
        "Should enable podman-restart for auto-start on boot");
  }

  @Test
  void podmanRestartFallbackCreatesServiceFile() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onceOnFail(
                "systemctl --user enable podman-restart", "Unit podman-restart.service not found")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(c -> c.contains("incus file push") && c.contains("podman-restart.service")),
        "Should push podman-restart.service file as fallback");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("systemctl --user daemon-reload")),
        "Should daemon-reload after creating service file");
  }

  @Test
  void podmanAlreadyInstalledSkipsAptInstall() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onOk("which podman", "/usr/bin/podman")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertFalse(
        cmds.stream()
            .anyMatch(
                c -> c.contains("apt-get install") && c.contains("podman") && c.contains("-qq")),
        "Should skip apt install when podman is already present");
    assertTrue(cmds.stream().anyMatch(c -> c.contains("loginctl enable-linger")));
    assertTrue(cmds.stream().anyMatch(c -> c.contains("podman.socket")));
  }

  @Test
  void podmanInstallFailureRecordsError() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("apt-get install -y -qq podman", "E: Unable to locate package podman");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to install Podman"));
    assertEquals("PODMAN_INSTALLED", tracker.currentState().error().failedPhase());
  }

  @Test
  void testcontainersEnvConfigured() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains("--mode 0644")
                        && c.contains("testcontainers.sh")),
        "Should push testcontainers.sh with mode 0644");
  }

  @Test
  void testcontainersAlreadyConfiguredSkips() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onOk("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:8/") && s.contains("already configured")));
  }

  @Test
  void jdkInstalledViaAdoptium() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("adoptium.net/artifactory/api/gpg/key/public")),
        "Should add Adoptium GPG key");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("incus file push") && c.contains("adoptium.list")),
        "Should push Adoptium apt source list");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("apt-get install") && c.contains("temurin-25-jdk")),
        "Should install temurin-25-jdk");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("incus file push") && c.contains("jdk-env.sh")),
        "Should push JAVA_HOME profile script");
  }

  @Test
  void jdkSkippedWhenNoRuntimes() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(steps.stream().anyMatch(s -> s.contains("skipped:9/") && s.contains("no JDK")));
    var cmds = shell.invocations();
    assertFalse(cmds.stream().anyMatch(c -> c.contains("temurin")));
  }

  @Test
  void jdkAlreadyInstalledSkips() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onOk("dpkg -s temurin-25-jdk", "Status: install ok installed")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:9/") && s.contains("already installed")));
  }

  @Test
  void jdkInstallFailureRecordsError() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("apt-get install -y -qq temurin-25-jdk", "E: Unable to locate package");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to install temurin-25-jdk"));
    assertEquals("JDK_INSTALLED", tracker.currentState().error().failedPhase());
  }

  @Test
  void nodeInstalledViaNodeSource() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("deb.nodesource.com/setup_22")),
        "Should run NodeSource setup for version 22");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("apt-get install") && c.contains("nodejs")),
        "Should install nodejs");
  }

  @Test
  void nodeSkippedWhenNoRuntimes() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(steps.stream().anyMatch(s -> s.contains("skipped:10/") && s.contains("no Node")));
  }

  @Test
  void nodeAlreadyInstalledSkips() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onOk("node --version", "v22.3.0")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:10/") && s.contains("already installed")));
  }

  @Test
  void nodeInstallFailureRecordsError() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("apt-get install -y -qq nodejs", "E: Unable to locate package");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to install Node.js"));
    assertEquals("NODE_INSTALLED", tracker.currentState().error().failedPhase());
  }

  private static ProjectDefinition configWithRepo() {
    return new ProjectDefinition(
        "acme-health",
        "Acme Health Platform",
        new ProjectDefinition.Resources(4, "12GB", "150GB"),
        "ubuntu/24.04",
        null,
        null,
        List.of(new ProjectDefinition.Repo("https://github.com/acme/api.git", "api", null)),
        null,
        null,
        null,
        null);
  }

  @Test
  void gitTakesTheBoxsIdentityAndTheTokenSetsCredentialsWithNoSshKeyScan() throws Exception {
    var shell = shellThroughStep10();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(
        configWithRepo(),
        hostYaml(),
        ProjectApplierTest.tokens(configWithRepo().repos(), Map.of("github.com", "ghp_test123")),
        GIT,
        null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(c -> c.contains("git config --global user.name") && c.contains("Acme Eng")),
        "Should set git user.name to the box's");
    assertTrue(
        cmds.stream()
            .anyMatch(
                c -> c.contains("git config --global user.email") && c.contains("eng@acme.com")),
        "Should set git user.email to the box's");
    assertFalse(
        cmds.stream().anyMatch(c -> c.contains("ssh-keyscan")), "a container clones over https");
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains("--mode 0600")
                        && c.contains(".git-credentials")),
        "Should write .git-credentials via file push with mode 0600");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("git config --global credential.helper store")),
        "Should configure credential helper store");
    ProjectApplierTest.assertGhLoggedIn(shell, "github.com", "ghp_test123");
  }

  /** Shell setup that succeeds through step 10 (Node skipped) for configs without JDK/Node. */
  private ScriptedShellExecutor shellThroughStep10() {
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onFail("incus info acme-health", "not found")
        .onOk("incus launch")
        .onOk("ip -4 addr show")
        .onFail("id dev", "no such user")
        .onOk("id -u dev", "1000")
        .onOk("useradd")
        .onFail("which podman", "")
        .onFail("test -f /etc/profile.d/testcontainers.sh", "")
        .onFail("crontab -l", "no crontab")
        .onOk("rev-parse --is-inside-work-tree --show-prefix", "true\n\n")
        .onOk(
            "git -C /home/dev/workspace/api remote get-url origin",
            "https://github.com/acme/api.git\n");
  }

  @Test
  void aFailedGhLoginFailsTheCloneStepThatWritesTheTokenStoreNamingTheHost() throws Exception {
    var shell = shellThroughStep10().onFail("gh auth login", "The token in GH_TOKEN is invalid.");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    var failed =
        assertThrows(
            IOException.class,
            () ->
                provisioner.provision(
                    configWithRepo(),
                    hostYaml(),
                    ProjectApplierTest.tokens(
                        configWithRepo().repos(), Map.of("github.com", "ghp_bad")),
                    GIT,
                    null));

    assertEquals(
        "Failed to log gh in for github.com in acme-health: The token in GH_TOKEN is invalid.",
        failed.getMessage());
    assertEquals(
        ProjectPhase.REPOS_CLONED,
        tracker()
            .load(ProjectProvisioner.inputs(configWithRepo(), Optional.empty()))
            .resumePoint()
            .orElseThrow());
  }

  /** Low 7 of the proof: a build given no identity, as a template's is, says it wrote none. */
  @Test
  void theGitStepOfABuildGivenNoIdentitySaysItIsNoOnes() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), null, null);

    assertTrue(
        steps.contains("done:11/20:No git identity: the instance is no one's"), steps.toString());
    assertFalse(
        shell.invocations().stream().anyMatch(c -> c.contains("git config --global user.")),
        shell.invocations().toString());
  }

  @Test
  void theGitStepGivesEveryContainerTheBoxsIdentity() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(steps.contains("done:11/20:Git identity configured"), steps.toString());
    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.endsWith("git config --global user.name Acme Eng")),
        cmds.toString());
    assertTrue(
        cmds.stream().anyMatch(c -> c.endsWith("git config --global user.email eng@acme.com")),
        cmds.toString());
  }

  @Test
  void gitTokenWithNullTokenSkipsCredentialStore() throws Exception {
    var shell = shellThroughStep10();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(configWithRepo(), hostYaml(), none(configWithRepo()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("git config --global user.name")),
        "Should still set git identity even without token");
    assertFalse(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains("--mode 0600")
                        && c.contains(".git-credentials")),
        "Should NOT write credentials when token is null");
    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:11/")),
        "Step 11 should complete successfully");
  }

  private static ProjectDefinition configWithMaven(String mavenVersion) {
    return new ProjectDefinition(
        "acme-health",
        "Acme Health Platform",
        new ProjectDefinition.Resources(4, "12GB", "150GB"),
        "ubuntu/24.04",
        null,
        new ProjectDefinition.Runtimes(0, null, mavenVersion, null),
        null,
        null,
        null,
        null,
        null);
  }

  @Test
  void mavenInstalledFromApacheCdn() throws Exception {
    var shell = shellThroughStep10().onFail("/opt/maven/bin/mvn --version", "No such file");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(
        configWithMaven("3.9.9"), hostYaml(), none(configWithMaven("3.9.9")), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("dlcdn.apache.org/maven/maven-3/3.9.9/binaries/apache-maven-3.9.9")),
        "Should download Maven 3.9.9 from Apache CDN");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("ln -sfn /opt/apache-maven-3.9.9 /opt/maven")),
        "Should create symlink");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("incus file push") && c.contains("maven-env.sh")),
        "Should push Maven environment script");
  }

  @Test
  void mavenFallsBackToApacheArchiveWhenCdnMisses() throws Exception {
    var shell =
        shellThroughStep10()
            .onFail("/opt/maven/bin/mvn --version", "No such file")
            .onceOnFail("dlcdn.apache.org/maven/maven-3/3.9.12", "curl: (22) 404 Not Found")
            .onOk("archive.apache.org/dist/maven/maven-3/3.9.12");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(
        configWithMaven("3.9.12"), hostYaml(), none(configWithMaven("3.9.12")), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains(
                        "dlcdn.apache.org/maven/maven-3/3.9.12/binaries/apache-maven-3.9.12")),
        "Should try the Apache CDN first");
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains(
                        "archive.apache.org/dist/maven/maven-3/3.9.12/binaries/apache-maven-3.9.12")),
        "Should fall back to the Apache archive");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("ln -sfn /opt/apache-maven-3.9.12 /opt/maven")),
        "Should create symlink after archive fallback succeeds");
  }

  @Test
  void mavenSkippedWhenNotRequested() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("skipped:12/") && s.contains("no Maven")),
        "Step 12 should be skipped when maven is null");
  }

  @Test
  void mavenAlreadyInstalledSkips() throws Exception {
    var shell =
        shellThroughStep10().onOk("/opt/maven/bin/mvn --version", "Apache Maven 3.9.9 (abc123)");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(
        configWithMaven("3.9.9"), hostYaml(), none(configWithMaven("3.9.9")), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:12/") && s.contains("already installed")),
        "Should skip when correct Maven version is already installed");
    var cmds = shell.invocations();
    assertFalse(
        cmds.stream().anyMatch(c -> c.contains("dlcdn.apache.org")),
        "Should NOT download when already installed");
  }

  @Test
  void mavenInstallFailureRecordsError() {
    var shell =
        shellThroughStep10()
            .onFail("/opt/maven/bin/mvn --version", "No such file")
            .onFail("dlcdn.apache.org/maven/maven-3/99.0.0", "curl: (22) 404 Not Found")
            .onFail("archive.apache.org/dist/maven/maven-3/99.0.0", "curl: (22) 404 Not Found");
    var tracker = tracker();
    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () ->
                provisioner.provision(
                    configWithMaven("99.0.0"),
                    hostYaml(),
                    none(configWithMaven("99.0.0")),
                    GIT,
                    null));
    assertTrue(ex.getMessage().contains("Failed to install Maven"));
    assertTrue(ex.getMessage().contains("dlcdn.apache.org"));
    assertTrue(ex.getMessage().contains("archive.apache.org"));
    assertEquals("MAVEN_INSTALLED", tracker.currentState().error().failedPhase());
  }

  /** A command that looks for Bun, prepares for it or installs it. */
  private static final Pattern BUN = Pattern.compile("/usr/local/bin/bun|unzip|bun-install");

  private static ProjectDefinition configWithBun(String bunVersion) {
    return minimalConfigWith(new ProjectDefinition.Runtimes(0, null, null, bunVersion));
  }

  private List<String> stepsOfBun(ScriptedShellExecutor shell, String version) throws Exception {
    var steps = new ArrayList<String>();
    new ProjectProvisioner(
            shell, tracker(), new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN)
        .provision(configWithBun(version), hostYaml(), none(configWithBun(version)), GIT, null);
    return steps;
  }

  /**
   * The release is pinned by the one argument after the script, which never holds the version, its
   * archive is checked against the release's sums before it is unpacked, and the binary lands where
   * every user's PATH finds it.
   */
  @Test
  void bunIsInstalledAtItsPinnedReleaseCheckedAndForEveryUser() throws Exception {
    var shell = minimalSuccessShell().onOk("/usr/local/bin/bun --version", "1.3.30\n");

    var steps = stepsOfBun(shell, "1.3.3");

    var install =
        shell.arguments().stream()
            .filter(command -> command.contains("bun-install"))
            .findFirst()
            .orElseThrow();
    assertEquals(List.of("incus", "exec", "simple", "--", "bash", "-c"), install.subList(0, 6));
    assertEquals(List.of("bun-install", "1.3.3"), install.subList(7, install.size()));
    var script = install.get(6);
    assertFalse(script.contains("1.3.3"), script);
    assertTrue(
        script.contains("release=https://github.com/oven-sh/bun/releases/download/bun-v$1\n"),
        script);
    assertTrue(
        script.indexOf("sha256sum -c --quiet -") > script.indexOf("$release/SHASUMS256.txt")
            && script.indexOf("sha256sum -c --quiet -") < script.indexOf("unzip -oq"),
        script);
    assertTrue(script.contains("install -m 0755 \"bun-$target/bun\" /usr/local/bin/bun"), script);
    assertTrue(
        shell.invocations().stream()
            .anyMatch(c -> c.endsWith("apt-get install -y -qq ca-certificates curl unzip")));
    assertTrue(steps.contains("step:13/20:Installing Bun 1.3.3..."), steps.toString());
    assertTrue(steps.contains("done:13/20:Bun 1.3.3"), steps.toString());
  }

  @Test
  void aDefinitionWithoutBunInstallsNoneAndRunsNothingForIt() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    new ProjectProvisioner(
            shell, tracker(), new RecordingListener(steps), Optional.empty(), OperatorCommand.PLAIN)
        .provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(steps.contains("skipped:13/20:no Bun requested"), steps.toString());
    assertEquals(List.of(), shell.invocations().stream().filter(BUN.asPredicate()).toList());
  }

  @Test
  void bunAlreadyAtTheVersionAskedIsNotFetchedAgain() throws Exception {
    var shell = minimalSuccessShell().onOk("/usr/local/bin/bun --version", "1.3.3\n");

    var steps = stepsOfBun(shell, "1.3.3");

    assertTrue(steps.contains("done:13/20:Bun 1.3.3 (already installed)"), steps.toString());
    assertEquals(
        List.of(), shell.invocations().stream().filter(c -> c.contains("bun-install")).toList());
  }

  @Test
  void aBunVersionThatWasNeverReleasedFailsTheBuildNamingItAndWhereToLook() {
    var shell =
        minimalSuccessShell(
            new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
                .onFail("bun-install 9.9.9", "curl: (22) The requested URL returned error: 404"));
    var tracker = tracker();
    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () ->
                provisioner.provision(
                    configWithBun("9.9.9"), hostYaml(), none(configWithBun("9.9.9")), GIT, null));

    assertEquals(
        "Failed to install Bun 9.9.9: curl: (22) The requested URL returned error: 404"
            + "\n  Check that Bun 9.9.9 is a release:"
            + " https://github.com/oven-sh/bun/releases/tag/bun-v9.9.9",
        ex.getMessage());
    assertEquals("BUN_INSTALLED", tracker.currentState().error().failedPhase());
  }

  @Test
  void bunWithoutItsPrerequisitesFailsBeforeAnythingIsFetched() {
    var shell = minimalSuccessShell().onFail("ca-certificates curl unzip", "E: no unzip");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () ->
                provisioner.provision(
                    configWithBun("1.3.3"), hostYaml(), none(configWithBun("1.3.3")), GIT, null));

    assertEquals("Failed to install Bun prerequisites: E: no unzip", ex.getMessage());
    assertEquals(
        List.of(), shell.invocations().stream().filter(c -> c.contains("bun-install")).toList());
  }

  @Test
  void aBunVersionThatIsNotDigitsAndDotsRunsNothing() {
    var shell = minimalSuccessShell();
    var evil = configWithBun("1.3.3; rm -rf /");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(evil, hostYaml(), none(evil), GIT, null));

    assertEquals(
        "Invalid Bun version '1.3.3; rm -rf /': must contain only digits and dots."
            + "\n  Example: runtimes.bun: 1.3.3",
        ex.getMessage());
    assertEquals(List.of(), shell.invocations().stream().filter(BUN.asPredicate()).toList());
  }

  private static ProjectDefinition configWithRepos(List<ProjectDefinition.Repo> repos) {
    return new ProjectDefinition(
        "acme-health",
        "Acme Health Platform",
        new ProjectDefinition.Resources(4, "12GB", "150GB"),
        "ubuntu/24.04",
        null,
        null,
        repos,
        null,
        null,
        null,
        null);
  }

  @Test
  void reposClonedAsDevUser() throws Exception {
    var repos =
        List.of(
            new ProjectDefinition.Repo("https://github.com/acme/app.git", "acme", null),
            new ProjectDefinition.Repo("https://github.com/acme/lib.git", "lib", null));
    var shell =
        shellThroughStep10()
            .onFail("test -d /home/dev/workspace/acme", "")
            .onFail("test -d /home/dev/workspace/lib", "");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(
        configWithRepos(repos), hostYaml(), none(configWithRepos(repos)), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("git clone")
                        && c.contains("acme/app.git")
                        && c.contains("--user 1000")),
        "Should clone acme repo as dev user");
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("git clone")
                        && c.contains("acme/lib.git")
                        && c.contains("--user 1000")),
        "Should clone lib repo as dev user");
    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:14/") && s.contains("2/2")),
        "Should report 2/2 repos cloned");
  }

  @Test
  void reposSkippedWhenNoneConfigured() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("skipped:14/") && s.contains("no repos")),
        "Step 14 should be skipped when repos is null");
  }

  @Test
  void repoAlreadyExistsIsSkipped() throws Exception {
    var repos =
        List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "acme", null));
    var shell =
        shellThroughStep10()
            .onOk("test -d /home/dev/workspace/acme", "")
            .onOk(
                "git -C /home/dev/workspace/acme remote get-url origin",
                "git@github.com:acme/app\n");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(
        configWithRepos(repos), hostYaml(), none(configWithRepos(repos)), GIT, null);

    var cmds = shell.invocations();
    assertFalse(
        cmds.stream().anyMatch(c -> c.contains("git clone")),
        "Should NOT clone when repo directory already exists");
    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:14/") && s.contains("0/1")),
        "Should report 0/1 repos cloned (existing skipped)");
  }

  @Test
  void repoWithBranchUsesBranchFlag() throws Exception {
    var repos =
        List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "acme", "develop"));
    var shell = shellThroughStep10().onFail("test -d /home/dev/workspace/acme", "");
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(
        configWithRepos(repos), hostYaml(), none(configWithRepos(repos)), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(c -> c.contains("git clone --branch develop") && c.contains("acme/app")),
        "Should use --branch flag when branch is specified");
  }

  @Test
  void aCheckoutOfAnotherRepositoryStopsTheStepBeforeItIsRecorded() {
    var repos =
        List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "acme", null));
    var shell =
        shellThroughStep10()
            .onOk("test -d /home/dev/workspace/acme", "")
            .onOk(
                "git -C /home/dev/workspace/acme remote get-url origin",
                "https://github.com/acme/legacy.git\n");
    var tracker = tracker();
    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var refused =
        assertThrows(
            IllegalStateException.class,
            () ->
                provisioner.provision(
                    configWithRepos(repos), hostYaml(), none(configWithRepos(repos)), GIT, null));

    assertEquals(
        "Repo 'acme' is a clone of https://github.com/acme/legacy.git, but the definition says"
            + " https://github.com/acme/app.git. Move it aside (it may hold work) or fix the URL.",
        refused.getMessage());
    assertEquals("REPOS_CLONED", tracker.currentState().error().failedPhase());
    assertFalse(tracker.isCompleted(ProjectPhase.REPOS_CLONED));
    assertFalse(shell.invocations().stream().anyMatch(c -> c.contains("git clone")));
  }

  @Test
  void repoCloneFailureThrows() {
    var repos =
        List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "acme", null));
    var shell =
        shellThroughStep10()
            .onFail("test -d /home/dev/workspace/acme", "")
            .onFail("git clone", "fatal: repository not found")
            .on("git ls-remote", new ShellExec.Result(128, "", "fatal: could not read Username"))
            .asks(url -> url.equals("https://github.com/acme/app.git"));
    var tracker = tracker();
    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IllegalStateException.class,
            () ->
                provisioner.provision(
                    configWithRepos(repos), hostYaml(), none(configWithRepos(repos)), GIT, null));
    var refused = (Remedied) ex;
    assertEquals(
        "github.com did not give acme-health's repo acme: the repo may ask for a token, or may not"
            + " exist.",
        refused.reason());
    assertEquals(
        Remedy.of(
            "Store a token for github.com that reads it, then try again: ",
            Remedy.sail("git login", "github.com"),
            "."),
        refused.remedy());
    assertTrue(ex.getCause().getMessage().contains("fatal: repository not found"));
    assertEquals("REPOS_CLONED", tracker.currentState().error().failedPhase());
  }

  /**
   * A failed clone is said by how far its repo could be read, asked again by exit status alone: the
   * token sentence is for a refusal, never for a host that cannot be reached, a branch that is not
   * there, or a clone that could not be written.
   */
  @Test
  void aFailedCloneIsSaidByHowFarItsRepoCouldBeReadNeverByGitsWords() {
    var repo = new ProjectDefinition.Repo("https://github.com/acme/app.git", "app", "develop");
    var given = Map.of("github.com", "ghp_given");
    var said = "remote: Repository not found.\nfatal: repository not found";

    var reasons = new ArrayList<String>();
    for (var reach : ProjectProvisioner.CloneReach.values()) {
      reasons.add(
          ((Remedied) ProjectProvisioner.cloneFailed(minimalConfig(), repo, given, reach, said))
              .reason());
    }

    assertEquals(
        List.of(
            "simple's repo app could be read, but its clone did not finish.",
            "github.com has no branch develop in simple's repo app.",
            "github.com did not give simple's repo app to the token stored for it: the token may"
                + " not read the repo, or the repo may not exist.",
            "github.com could not be reached to clone simple's repo app."),
        reasons);
    assertTrue(reasons.stream().noneMatch(reason -> reason.contains("fatal")));
  }

  /**
   * How far a failed clone's repo could be read is asked by exit status: {@code git ls-remote
   * --exit-code} answering 0 (read), 2 (no such branch), or else, then the host's own 401 to a
   * plain request telling a refusal from a host not reached.
   */
  @Test
  void aFailedClonesRepoIsAskedAgainByExitStatusAndTheHostsOwnAnswer() throws Exception {
    var repos =
        List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "acme", "develop"));
    var said = new ArrayList<String>();
    for (var answer :
        List.of(
            new ShellExec.Result(0, "abc refs/heads/develop", ""),
            new ShellExec.Result(2, "", ""),
            new ShellExec.Result(128, "", "fatal"))) {
      var shell =
          shellThroughStep10()
              .onFail("test -d /home/dev/workspace/acme", "")
              .onFail("git clone", "fatal: something")
              .on("git ls-remote", answer);
      var refused =
          assertThrows(
              IllegalStateException.class,
              () ->
                  new ProjectProvisioner(
                          shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN)
                      .provision(
                          configWithRepos(repos),
                          hostYaml(),
                          none(configWithRepos(repos)),
                          GIT,
                          null));
      said.add(((Remedied) refused).reason());
      assertTrue(
          shell.invocations().stream()
              .anyMatch(
                  c ->
                      c.endsWith(
                          "git ls-remote --exit-code -- https://github.com/acme/app.git"
                              + " refs/heads/develop")));
      Files.deleteIfExists(tempDir.resolve("provision-state.yaml"));
    }

    assertEquals(
        List.of(
            "acme-health's repo acme could be read, but its clone did not finish.",
            "github.com has no branch develop in acme-health's repo acme.",
            "github.com could not be reached to clone acme-health's repo acme."),
        said);
  }

  /**
   * M2: a run cut mid-clone resumes to a whole repo. The clone is made beside the repo's directory
   * and renamed into place, so the cut leaves no half a clone where the repo goes; the run that
   * resumes removes the leftover and clones again.
   */
  @Test
  void aRunCutMidCloneResumesToAWholeRepoNeverToTheHalfTheCutLeft() throws Exception {
    var repos =
        List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "acme", null));
    var config = configWithRepos(repos);
    var cut =
        shellThroughStep10()
            .onFail("test -d /home/dev/workspace/acme", "")
            .onThrow("git clone", new IOException("the exec ended with sail-api"));
    assertThrows(
        IOException.class,
        () ->
            new ProjectProvisioner(cut, tracker(), null, Optional.empty(), OperatorCommand.PLAIN)
                .provision(config, hostYaml(), none(config), GIT, null));

    var resumed = shellThroughStep10().onFail("test -d /home/dev/workspace/acme", "");
    var tracker = tracker();
    new ProjectProvisioner(resumed, tracker, null, Optional.empty(), OperatorCommand.PLAIN)
        .provision(config, hostYaml(), none(config), GIT, null);

    var partial = "/home/dev/workspace/acme" + ProjectProvisioner.PARTIAL;
    var cleared = indexOf(resumed, "rm -rf -- " + partial);
    var cloned = indexOf(resumed, "git clone -- https://github.com/acme/app.git " + partial);
    var placed = indexOf(resumed, "mv -T -- " + partial + " /home/dev/workspace/acme");
    assertTrue(
        cleared >= 0 && cleared < cloned && cloned < placed, resumed.invocations().toString());
    assertTrue(tracker.isComplete());
  }

  @Test
  void workspaceFilesSkippedWhenNoFilesDirIsGiven() throws Exception {
    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("skipped:15/") && s.contains("no shared files")));
  }

  @Test
  void workspaceFilesSkippedWhenNoFilesDirectory() throws Exception {
    var sailYaml = tempDir.resolve("sail.yaml");
    java.nio.file.Files.writeString(sailYaml, "name: test");

    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(
        fullConfig(), hostYaml(), none(fullConfig()), GIT, sailYaml.getParent().resolve("files"));

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("skipped:15/") && s.contains("no shared files")));
  }

  @Test
  void workspaceFilesPushedWhenFilesDirectoryExists() throws Exception {
    var filesDir = tempDir.resolve("files");
    java.nio.file.Files.createDirectories(filesDir.resolve("outline"));
    java.nio.file.Files.writeString(filesDir.resolve("outline/.env"), "KEY=VALUE");
    java.nio.file.Files.writeString(filesDir.resolve("setup.sh"), "#!/bin/bash");
    WorkspaceFiles.mode(filesDir.resolve("setup.sh"), 0755);
    var sailYaml = tempDir.resolve("sail.yaml");
    java.nio.file.Files.writeString(sailYaml, "name: test");

    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(
        fullConfig(), hostYaml(), none(fullConfig()), GIT, sailYaml.getParent().resolve("files"));

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:15/") && s.contains("2 workspace file(s)")));
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains("--uid 1000")
                        && c.contains("--gid 1000")
                        && c.contains("/home/dev/workspace/")));
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains("setup.sh")
                        && c.contains("--mode 0755")),
        "Shell scripts should be pushed with --mode 0755");
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                c ->
                    c.contains("incus file push")
                        && c.contains(".env")
                        && !c.contains("--mode 0755")),
        "Non-script files should not have --mode 0755");
  }

  @Test
  void aWorkspaceFileWhoseSftpServerClosedBeforeItsHandshakeIsPushedOnceMore() throws Exception {
    var filesDir = Files.createDirectories(tempDir.resolve("files"));
    Files.writeString(filesDir.resolve("notes.md"), "Notes.");
    var shell =
        allSuccessShell()
            .onceOnFail(
                "/home/dev/workspace/notes.md",
                "Error: error receiving version packet from server: server unexpectedly closed"
                    + " connection: unexpected EOF\n");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, filesDir);

    var pushes =
        shell.arguments().stream()
            .filter(argv -> argv.getLast().equals("acme-health/home/dev/workspace/notes.md"))
            .toList();
    assertEquals(2, pushes.size(), pushes.toString());
    assertEquals(pushes.getFirst(), pushes.getLast());
    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:15/") && s.contains("1 workspace file(s)")),
        steps.toString());
  }

  @Test
  void provisioningLeavesTheProjectsSkillsOutOfTheWorkspace() throws Exception {
    var filesDir = tempDir.resolve("files");
    java.nio.file.Files.createDirectories(filesDir.resolve(".sail/skills/acme-review"));
    java.nio.file.Files.writeString(
        filesDir.resolve(".sail/skills/acme-review/SKILL.md"), "Judge.");
    java.nio.file.Files.writeString(filesDir.resolve("notes.md"), "Notes.");
    var sailYaml = tempDir.resolve("sail.yaml");
    java.nio.file.Files.writeString(sailYaml, "name: test");
    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(
        fullConfig(), hostYaml(), none(fullConfig()), GIT, sailYaml.getParent().resolve("files"));

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:15/") && s.contains("1 workspace file(s)")),
        steps.toString());
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                c -> c.contains("incus file push") && c.endsWith("/home/dev/workspace/notes.md")));
    assertTrue(
        shell.invocations().stream().noneMatch(c -> c.contains(".sail/skills")),
        "nothing under .sail/skills/ reaches ~/workspace");
  }

  @Test
  void aProjectWhoseOnlyFilesAreSkillsIsToldItsFilesDirectoryIsEmpty() throws Exception {
    var filesDir = tempDir.resolve("files");
    java.nio.file.Files.createDirectories(filesDir.resolve(".sail/skills/acme-review"));
    java.nio.file.Files.writeString(
        filesDir.resolve(".sail/skills/acme-review/SKILL.md"), "Judge.");
    var sailYaml = tempDir.resolve("sail.yaml");
    java.nio.file.Files.writeString(sailYaml, "name: test");
    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(
        fullConfig(), hostYaml(), none(fullConfig()), GIT, sailYaml.getParent().resolve("files"));

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("skipped:15/") && s.contains("no shared files")),
        steps.toString());
    assertTrue(shell.invocations().stream().noneMatch(c -> c.contains(".sail/skills")));
  }

  @Test
  void workspaceFilesSkippedWhenFilesDirEmpty() throws Exception {
    java.nio.file.Files.createDirectories(tempDir.resolve("files"));
    var sailYaml = tempDir.resolve("sail.yaml");
    java.nio.file.Files.writeString(sailYaml, "name: test");

    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(
        fullConfig(), hostYaml(), none(fullConfig()), GIT, sailYaml.getParent().resolve("files"));

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("skipped:15/") && s.contains("no shared files")));
  }

  @Test
  void servicesProvisionedViaPodmanRun() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("podman run -d --restart=always --name postgres")
                        && c.contains("-p 5432:5432")
                        && c.contains("postgres:16")),
        "Should run postgres via podman run with correct flags");
  }

  @Test
  void servicesSkippedWhenNoneConfigured() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("skipped:16/") && s.contains("no services")));
  }

  @Test
  void serviceAlreadyExistsIsSkipped() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onOk("podman container inspect", "{}")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(steps.stream().anyMatch(s -> s.contains("done:16/") && s.contains("0/1")));
    var cmds = shell.invocations();
    assertFalse(
        cmds.stream().anyMatch(c -> c.contains("podman run")),
        "Should not run podman run for existing service");
  }

  @Test
  void serviceStartFailureRecordsError() {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("podman run", "Error: image not found");
    var tracker = tracker();

    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () -> provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to start service 'postgres'"));
    assertEquals("SERVICES_PROVISIONED", tracker.currentState().error().failedPhase());
  }

  @Test
  void multipleServicesProvisionedInOrder() throws Exception {
    var services = new LinkedHashMap<String, ProjectDefinition.Service>();
    services.put(
        "postgres",
        new ProjectDefinition.Service("postgres:16", List.of(5432), Map.of(), null, null));
    services.put(
        "meilisearch",
        new ProjectDefinition.Service(
            "getmeili/meilisearch:latest", List.of(7700), Map.of(), null, null));
    var config =
        new ProjectDefinition(
            "acme-health",
            "Multi-service",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            null,
            null,
            null,
            services,
            null,
            null,
            null);
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(config, hostYaml(), none(config), GIT, null);

    var cmds = shell.invocations();
    var pgIdx = indexOfContaining(cmds, "--name postgres");
    var msIdx = indexOfContaining(cmds, "--name meilisearch");
    assertTrue(pgIdx > 0 && msIdx > 0 && pgIdx < msIdx, "postgres before meilisearch");
    assertTrue(steps.stream().anyMatch(s -> s.contains("done:16/") && s.contains("2/2")));
  }

  @Test
  void pruneCronConfigured() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("crontab -u dev")),
        "Should install crontab for dev user");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("incus file push") && c.contains("sail-crontab.")),
        "Should push crontab via temp file");
  }

  @Test
  void pruneCronAlreadyConfiguredSkips() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onOk("crontab -l", "0 * * * * /home/dev/.sail/cleanup-containers.sh >/dev/null 2>&1");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:17/") && s.contains("already configured")));
  }

  @Test
  void agentToolsDefaultsToTypeWhenInstallIsNull() throws Exception {
    var shell = allSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:18/") && s.contains("claude-code")),
        "Step 18 should install agent type when install list is null");
  }

  @Test
  void agentToolsSkippedWhenNoAgentConfig() throws Exception {
    var shell = minimalSuccessShell();
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(minimalConfig(), hostYaml(), none(minimalConfig()), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("skipped:18/") && s.contains("no agent")),
        "Step 18 should be skipped when agent config is null");
  }

  @Test
  void agentToolsAlreadyInstalledSkipsInstall() throws Exception {
    var configWithInstall =
        new ProjectDefinition(
            "acme-health",
            "Acme Health",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            null,
            new ProjectDefinition.Runtimes(25, "22", null, null),
            null,
            Map.of(
                "postgres",
                new ProjectDefinition.Service("postgres:16", List.of(5432), Map.of(), null, null)),
            null,
            new ProjectDefinition.Agent(
                "claude-code", true, "sail/", List.of("claude-code"), Map.of(), null, null),
            null);
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab")
            .onOk("which claude", "/home/dev/.local/bin/claude");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(configWithInstall, hostYaml(), none(configWithInstall), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:18/") && s.contains("0/1")),
        "Should report 0/1 tools (already installed)");
    var cmds = shell.invocations();
    assertFalse(
        cmds.stream().anyMatch(c -> c.contains("claude.ai/install.sh")),
        "Should NOT run install when claude is already on PATH");
  }

  @Test
  void agentToolsInstallFailureRecordsError() {
    var configWithInstall =
        new ProjectDefinition(
            "acme-health",
            "Acme Health",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            null,
            new ProjectDefinition.Runtimes(25, "22", null, null),
            null,
            Map.of(
                "postgres",
                new ProjectDefinition.Service("postgres:16", List.of(5432), Map.of(), null, null)),
            null,
            new ProjectDefinition.Agent(
                "claude-code", true, "sail/", List.of("claude-code"), Map.of(), null, null),
            null);
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("node --version", "not found")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab")
            .onFail("which claude", "")
            .onFail("claude.ai/install.sh", "Connection refused");
    var tracker = tracker();
    var provisioner =
        new ProjectProvisioner(shell, tracker, null, Optional.empty(), OperatorCommand.PLAIN);

    var ex =
        assertThrows(
            IOException.class,
            () ->
                provisioner.provision(
                    configWithInstall, hostYaml(), none(configWithInstall), GIT, null));
    assertTrue(ex.getMessage().contains("Failed to install agent CLI"));
    assertEquals("AGENT_TOOLS_INSTALLED", tracker.currentState().error().failedPhase());
  }

  @Test
  void multipleAgentToolsInstalled() throws Exception {
    var configWithMultiple =
        new ProjectDefinition(
            "acme-health",
            "Acme Health",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            null,
            new ProjectDefinition.Runtimes(0, "22", null, null),
            null,
            null,
            null,
            new ProjectDefinition.Agent(
                "claude-code",
                true,
                "sail/",
                List.of("claude-code", "codex", "antigravity"),
                Map.of(),
                null,
                null),
            null);
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("node --version", "not found")
            .onFail("crontab -l", "no crontab")
            .onFail("which claude", "")
            .onFail("which codex", "")
            .onFail("which agy", "")
            .onOk("which node", "/usr/bin/node");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(configWithMultiple, hostYaml(), none(configWithMultiple), GIT, null);

    assertTrue(
        steps.stream().anyMatch(s -> s.contains("done:18/") && s.contains("3/3")),
        "Should install 3/3 agent tools");
    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("claude.ai/install.sh")), "Should install claude");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("chatgpt.com/codex/install.sh")),
        "Should install codex via the native script");
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("antigravity.google/cli/install.sh | bash")),
        "Should install agy via Google's script");
  }

  @Test
  void writeProjectStateUsesFilePush() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream().anyMatch(c -> c.contains("incus file push") && c.contains("project.yaml")),
        "project.yaml should be written via incus file push");
    assertFalse(
        cmds.stream().anyMatch(c -> c.contains("echo") && c.contains("project.yaml")),
        "project.yaml should NOT use echo shell pattern");
  }

  @Test
  void devUserCommandsUseCorrectIncusFlags() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    var socketCmd =
        cmds.stream().filter(c -> c.contains("podman.socket")).findFirst().orElseThrow();
    assertTrue(socketCmd.contains("--user 1000"), "Should exec as UID 1000");
    assertTrue(socketCmd.contains("--group 1000"), "Should exec as GID 1000");
    assertTrue(socketCmd.contains("HOME=/home/dev"), "Should set HOME");
    assertTrue(socketCmd.contains("XDG_RUNTIME_DIR=/run/user/1000"), "Should set XDG_RUNTIME_DIR");

    var podmanRun = cmds.stream().filter(c -> c.contains("podman run")).findFirst().orElseThrow();
    assertTrue(podmanRun.contains("--user 1000"), "podman run should exec as dev user");
  }

  @Test
  void rootCommandsUseStandardExecPrefix() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    var aptCmd = cmds.stream().filter(c -> c.contains("apt-get update")).findFirst().orElseThrow();
    assertTrue(aptCmd.startsWith("incus exec acme-health --"));
    assertFalse(aptCmd.contains("--user 1000"), "apt-get should run as root, not dev user");
  }

  @Test
  void commandOrderingIsCorrect() throws Exception {
    var shell = allSuccessShell();
    var provisioner =
        new ProjectProvisioner(shell, tracker(), null, Optional.empty(), OperatorCommand.PLAIN);

    provisioner.provision(fullConfig(), hostYaml(), none(fullConfig()), GIT, null);

    var cmds = shell.invocations();
    var launch = indexOfContaining(cmds, "incus launch");
    var diskSet = indexOfContaining(cmds, "incus config device override");
    var limitsSet = indexOfContaining(cmds, "limits.cpu=");
    var aptUpdate = indexOfContaining(cmds, "apt-get update");
    var aptInstall = indexOfContaining(cmds, "apt-get install");
    var sshEnable = indexOfContaining(cmds, "systemctl enable --now ssh");
    var loginctlLinger = indexOfContaining(cmds, "loginctl enable-linger");
    var podmanRun = indexOfContaining(cmds, "podman run");

    assertTrue(launch < diskSet, "launch before disk quota");
    assertTrue(diskSet < limitsSet, "disk before limits");
    assertTrue(limitsSet < aptUpdate, "limits before apt-get");
    assertTrue(aptUpdate < aptInstall, "update before install");
    assertTrue(aptInstall < sshEnable, "install before ssh");
    assertTrue(sshEnable < loginctlLinger, "ssh before podman setup");
    assertTrue(loginctlLinger < podmanRun, "linger before podman run");
  }

  private static int indexOfContaining(List<String> list, String substring) {
    for (var i = 0; i < list.size(); i++) {
      if (list.get(i).contains(substring)) {
        return i;
      }
    }
    return -1;
  }

  @Test
  void provisioningInstallsSailsSkillAndWritesNoContextFile() throws Exception {
    var config =
        new ProjectDefinition(
            "acme-health",
            "Acme Health",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            null,
            new ProjectDefinition.Runtimes(25, null, null, null),
            null,
            Map.of(
                "postgres",
                new ProjectDefinition.Service("postgres:16", List.of(5432), Map.of(), null, null)),
            null,
            new ProjectDefinition.Agent(
                "claude-code", true, "sail/", List.of("claude-code"), Map.of(), null, null),
            null);
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus info acme-health", "not found")
            .onOk("incus launch")
            .onOk("ip -4 addr show")
            .onFail("id dev", "no such user")
            .onOk("id -u dev", "1000")
            .onOk("useradd")
            .onFail("which podman", "")
            .onFail("test -f /etc/profile.d/testcontainers.sh", "")
            .onFail("dpkg -s temurin-25-jdk", "not installed")
            .onOk("echo $VERSION_CODENAME", "noble")
            .onFail("podman container inspect", "no such container")
            .onFail("crontab -l", "no crontab")
            .onOk("which claude", "/home/dev/.local/bin/claude");
    var steps = new ArrayList<String>();
    var provisioner =
        new ProjectProvisioner(
            shell,
            tracker(),
            new RecordingListener(steps),
            Optional.empty(),
            OperatorCommand.PLAIN);

    provisioner.provision(config, hostYaml(), none(config), GIT, null);

    var cmds = shell.invocations();
    assertTrue(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("file push")
                        && c.contains("/home/dev/.claude/.sail-stage-build-spec-board.")
                        && c.endsWith("/SKILL.md")),
        "sail's spec-board skill is installed for the project's harness on provision");
    assertFalse(
        cmds.stream()
            .anyMatch(
                c ->
                    c.contains("file push")
                        && (c.contains("CLAUDE.md")
                            || c.contains("AGENTS.md")
                            || c.contains("/workspace/"))),
        "sail writes no context file, in the home or the workspace, on provision");
    assertTrue(
        steps.stream().anyMatch(s -> s.startsWith("done:19/") && s.contains("spec-board")),
        steps.toString());
  }

  /** Records all step events for assertion. */
  private record RecordingListener(List<String> events) implements ProvisionListener {
    @Override
    public void onStep(int step, int total, String description) {
      events.add("step:" + step + "/" + total + ":" + description);
    }

    @Override
    public void onStepDone(int step, int total, String detail) {
      events.add("done:" + step + "/" + total + ":" + detail);
    }

    @Override
    public void onStepSkipped(int step, int total, String detail) {
      events.add("skipped:" + step + "/" + total + ":" + detail);
    }

    @Override
    public void onStepFailed() {
      events.add("failed");
    }
  }

  private static int indexOf(ScriptedShellExecutor shell, String part) {
    var calls = shell.invocations();
    for (var i = 0; i < calls.size(); i++) {
      if (calls.get(i).contains(part)) {
        return i;
      }
    }
    return -1;
  }
}
