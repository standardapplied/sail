/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.Main;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.LocalIdentity;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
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
import org.junit.jupiter.params.provider.CsvSource;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Model.CommandSpec;
import picocli.CommandLine.Spec;

class InitCommandTest {

  @TempDir Path tempDir;

  private final List<String> ran = new ArrayList<>();
  private String failing;
  private String refusal;
  private boolean root = true;
  private String sudoUser = "dev";
  private OperatorCommand operator = OperatorCommand.PLAIN;
  private Path hostConfig;
  private Path database;

  @BeforeEach
  void freshBox() {
    hostConfig = tempDir.resolve("host.yaml");
    database = tempDir.resolve("sail.db");
    gitConfig.put("user.name", "Root Person");
    gitConfig.put("user.email", "root@box");
  }

  private final Map<String, String> gitConfig = new HashMap<>();
  private final Map<String, String> answers = new HashMap<>();
  private final LocalIdentity identity = new LocalIdentity(new GitConfig());

  private int init(String... args) {
    refusal = null;
    var command =
        new CommandLine(
            new InitCommand(
                () ->
                    new InitCommand.Box(
                        root,
                        sudoUser,
                        () -> hostConfig,
                        () -> database,
                        this::homeOf,
                        identity,
                        answers::get,
                        operator,
                        this::runStep)));
    command.setExecutionExceptionHandler(
        (failure, line, parsed) -> {
          refusal = failure.getMessage();
          return 1;
        });
    return command.execute(args);
  }

  private Path homeOf(String user) {
    var passwd =
        new ScriptedShellExecutor()
            .onOk(
                "getent passwd -- " + user,
                user + ":x:1001:1001::" + tempDir.resolve("srv").resolve(user) + ":/bin/bash\n");
    return SailPaths.accountHome(passwd, user);
  }

  private boolean runStep(Object command, String... args) {
    if (command instanceof HostInitCommand host) {
      assertEquals(null, host.failureHint(), "host init inside init offers no --dry-run");
    }
    var step = (command.getClass().getSimpleName() + " " + String.join(" ", args)).strip();
    ran.add(step);
    if (step.equals(failing)) {
      return false;
    }
    if (step.startsWith("HostInitCommand")) {
      writeHostConfig("storage_backend: dir\n");
    }
    if (command instanceof HostServiceInstallCommand) {
      writeFile(systemUnit(), "[Unit]\n");
    }
    return true;
  }

  private void writeHostConfig(String yaml) {
    writeFile(hostConfig, yaml);
  }

  private void writeFile(Path file, String text) {
    try {
      Files.writeString(file, text);
    } catch (Exception e) {
      throw new IllegalStateException(e);
    }
  }

  private Path systemUnit() {
    return tempDir.resolve("sail-api.service");
  }

  private void installUserService(String user) throws Exception {
    var unit = tempDir.resolve("srv").resolve(user).resolve(".sail/services/sail-api.service");
    var link =
        tempDir.resolve("srv").resolve(user).resolve(".config/systemd/user/sail-api.service");
    Files.createDirectories(unit.getParent());
    Files.createDirectories(link.getParent());
    Files.writeString(unit, "[Unit]\n");
    Files.createSymbolicLink(link, unit);
  }

  private FdeStore.Fde enrolled(String handle) {
    try (var db = Sqlite.open(database)) {
      new SchemaManager(db).migrate();
      return new FdeStore(db).byHandle(handle).orElseThrow();
    }
  }

  @Test
  void aSudoUsersBoxInstallsSystemServicesAndEnrolsOperatorAsAdmin() throws Exception {
    assertEquals(0, init("--handle", "ada"));

    assertEquals(
        List.of("HostInitCommand --yes", "HostServiceInstallCommand", "HostSshIdentityCommand"),
        ran);
    assertEquals("ada", HostYaml.fromMap(YamlUtil.parseFile(hostConfig)).handle());
    var fde = enrolled("ada");
    assertEquals("admin", fde.role());
    assertEquals("Root Person", fde.displayName());
    assertEquals("root@box", fde.email());
  }

  @ParameterizedTest
  @CsvSource({"false, sail", "true, sudo sail"})
  void nextStepsNameTheCallersCommand(boolean sudo, String here) {
    operator = sudo ? OperatorCommand.SUDO : OperatorCommand.PLAIN;
    var printed = new ByteArrayOutputStream();
    var originalOut = System.out;
    System.setOut(new PrintStream(printed, true, StandardCharsets.UTF_8));
    try {
      assertEquals(0, init("--handle", "ada"));
    } finally {
      System.setOut(originalOut);
    }

    var nl = System.lineSeparator();
    assertTrue(
        printed
            .toString(StandardCharsets.UTF_8)
            .endsWith(
                nl
                    + "  ✓ This box is ready."
                    + nl
                    + "  Add engineers with '"
                    + here
                    + " fde add <handle> --role member' and enroll them with '"
                    + here
                    + " fde enroll <handle>'."
                    + nl),
        printed.toString(StandardCharsets.UTF_8));
  }

  @Test
  void operatorIsAddedWithTheNameAndEmailGiven() {
    assertEquals(0, init("--handle", "ada", "--name", "Ada L", "--email", "ada@example.com"));

    var fde = enrolled("ada");
    assertEquals("Ada L", fde.displayName());
    assertEquals("ada@example.com", fde.email());
  }

  @Test
  void operatorIsAskedForWhenNotGiven() {
    answers.put("Your FDE handle", " ada ");

    assertEquals(0, init());

    assertEquals("ada", enrolled("ada").handle());
  }

  @Test
  void operatorIsAddedWithTheNameAndEmailTheBoxCommitsAs() {
    gitConfig.put("user.name", "Ada L");
    gitConfig.put("user.email", "ada@example.com");

    assertEquals(0, init("--handle", "ada"));

    var fde = enrolled("ada");
    assertEquals("Ada L", fde.displayName());
    assertEquals("ada@example.com", fde.email());
  }

  @Test
  void anInvalidRosterEmailIsRefusedBeforeAnyStep() {
    assertEquals(1, init("--handle", "ada", "--email", "ada"));

    assertEquals(
        "Invalid email: 'ada'. Must be one address, like ada@example.com. Re-run with --email"
            + " \"...\".",
        refusal);
    assertEquals(List.of(), ran);
  }

  @Test
  void aGitNameInitCannotTakeIsRefusedBeforeAnyStepNamingTheFlag() {
    gitConfig.put("user.name", "Ada\tL");

    assertEquals(1, init("--handle", "ada"));

    assertEquals(
        "Invalid name: must be 1 to 128 characters on one line, with no control characters."
            + " Re-run with --name \"...\".",
        refusal);
    assertEquals(List.of(), ran);
  }

  @Test
  void initWithNoOperatorIsRefusedBeforeAnyStep() {
    assertEquals(1, init());

    assertEquals(
        "This box's operator needs an FDE handle. Re-run with --handle <handle>.", refusal);
    assertEquals(List.of(), ran);
  }

  @Test
  void operatorWithAnInvalidHandleIsRefusedBeforeAnyStep() {
    assertEquals(1, init("--handle", "ada lovelace"));

    assertEquals(
        "Invalid FDE handle: 'ada lovelace'. Must match [A-Za-z0-9][A-Za-z0-9._-]*, max 63"
            + " characters.",
        refusal);
    assertEquals(List.of(), ran);
  }

  @Test
  void aBoxAlreadyActingAsAnotherFdeIsRefusedNamingBothBeforeAnyStep() {
    writeHostConfig("storage_backend: dir\nhandle: grace\n");

    assertEquals(1, init("--handle", "ada"));

    assertEquals(
        "This box is already configured for FDE 'grace', not 'ada'. Change it with 'sail host"
            + " config set handle ada'.",
        refusal);
    assertEquals(List.of(), ran);
  }

  @Test
  void withoutRootInitRefusesBeforeAnyStepEvenWithSudoUserSet() {
    root = false;

    assertEquals(1, init("--handle", "ada"));

    assertEquals("Root privileges required. Run with: sudo sail init --handle ada", refusal);
    assertEquals(List.of(), ran);
  }

  @Test
  void aSudoUserWhoAlreadyRunsAUserServiceIsRefusedBeforeAnythingIsWritten() throws Exception {
    installUserService("dev");

    assertEquals(1, init("--handle", "ada"));

    assertEquals(
        "dev already runs sail-api as a user service ("
            + tempDir.resolve("srv/dev/.sail/services/sail-api.service")
            + "), so this box is set up for dev: run sail as dev, without sudo. To set the box up"
            + " as root instead, first run 'sail host service uninstall' as dev.",
        refusal);
    assertEquals(List.of(), ran);
    assertEquals(false, Files.exists(hostConfig));
  }

  @Test
  void anotherAccountsUserServiceIsNotTheSudoUsers() throws Exception {
    installUserService("mady");

    assertEquals(0, init("--handle", "ada"));
  }

  @Test
  void rootWithoutSudoNeverLooksForAUserService() throws Exception {
    sudoUser = "root";
    installUserService("root");

    assertEquals(0, init("--handle", "ada"));
    sudoUser = null;
    assertEquals(0, init());
  }

  @Test
  void reRunningOnAConvergedBoxRunsOnlyItsIdempotentStepsAsTheOperatorItHas() {
    assertEquals(0, init("--handle", "ada"));
    ran.clear();

    assertEquals(0, init());

    assertEquals(List.of("HostServiceInstallCommand", "HostSshIdentityCommand"), ran);
  }

  @ParameterizedTest
  @CsvSource({"PLAIN, sail", "SUDO, sudo sail"})
  void aFailedProvisioningStopsSetupNamingTheCommandAsTyped(String reader, String sail) {
    operator = reader.equals("PLAIN") ? OperatorCommand.PLAIN : OperatorCommand.SUDO;
    failing = "HostInitCommand --yes";

    assertEquals(1, init("--handle", "h"));

    assertEquals(
        "Setup stopped at the step marked ✗ above. Fix the cause above and re-run: "
            + sail
            + " init --handle h",
        refusal);
    assertEquals(List.of("HostInitCommand --yes"), ran);
  }

  @Test
  void aStoppedSetupNamesEveryWordTypedQuoted() {
    failing = "HostServiceInstallCommand";

    assertEquals(1, init("--handle", "ada", "--name", "Ada L", "--email", "a@b"));

    assertEquals(
        "Setup stopped at the step marked ✗ above. Fix the cause above and re-run: sail init"
            + " --handle ada --name 'Ada L' --email a@b",
        refusal);
  }

  /** {@code git config --global} of one account: {@code --get} reads it, a key and value set it. */
  private final class GitConfig implements ShellExec {
    @Override
    public Result exec(List<String> command) {
      assertEquals(List.of("git", "config", "--global"), command.subList(0, 3));
      if (command.get(3).equals("--get")) {
        var value = gitConfig.get(command.get(4));
        return value == null ? new Result(1, "", "") : new Result(0, value + "\n", "");
      }
      gitConfig.put(command.get(3), command.get(4));
      return new Result(0, "", "");
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout) {
      return exec(command);
    }

    @Override
    public boolean isDryRun() {
      return false;
    }
  }

  @Test
  void aBoxThatAlreadyHasAGitIdentityKeepsIt() {
    gitConfig.put("user.name", "Root Person");
    gitConfig.put("user.email", "root@box");

    assertEquals(0, init("--handle", "ada", "--name", "A B", "--email", "a@b"));

    assertEquals(Map.of("user.name", "Root Person", "user.email", "root@box"), gitConfig);
  }

  @Test
  void aBoxTakesItsGitIdentityFromInitSoItsContainersCommitAsIt() {
    gitConfig.clear();
    assertEquals(0, init("--handle", "ada", "--name", "A B", "--email", "a@b"));

    assertEquals(Map.of("user.name", "A B", "user.email", "a@b"), gitConfig);
    var git = identity.git();
    assertEquals("A B", git.name());
    assertEquals("a@b", git.email());
  }

  @Test
  void paddedRosterFlagsAreStrippedAndABlankOneFallsBackToTheGitIdentity() throws Exception {
    assertEquals(0, init("--handle", "ada", "--name", " Ada L ", "--email", " ada@example.com "));
    var fde = enrolled("ada");
    assertEquals("Ada L", fde.displayName());
    assertEquals("ada@example.com", fde.email());

    Files.deleteIfExists(hostConfig);
    assertEquals(0, init("--handle", "grace", "--name", ""));
    assertEquals("Root Person", enrolled("grace").displayName());
  }

  @Test
  void aBoxWithNoGitIdentityAsksForIt() {
    gitConfig.clear();
    answers.put("Your full name", " A B ");
    answers.put("Your email", "a@b");

    assertEquals(0, init("--handle", "ada"));

    assertEquals(Map.of("user.name", "A B", "user.email", "a@b"), gitConfig);
  }

  @Test
  void theIdentityIsAskedBeforeTheFirstStepAndGivenOnlyOnceSetupFinished() {
    gitConfig.clear();
    answers.put("Your full name", "A B");
    failing = "HostServiceInstallCommand";

    assertEquals(1, init("--handle", "ada", "--email", "a@b"));

    assertEquals(Map.of(), gitConfig);
    failing = null;
    answers.clear();
    assertEquals(0, init("--handle", "ada", "--name", "A B", "--email", "a@b"));
    assertEquals(Map.of("user.name", "A B", "user.email", "a@b"), gitConfig);
  }

  @Test
  void aBoxLeftWithNoGitIdentityIsRefusedBeforeAnyStep() {
    gitConfig.clear();

    assertEquals(1, init("--handle", "ada"));

    assertEquals(
        "This box has no git user.name set, so a project here can't take on your identity."
            + " Re-run with --name \"...\".",
        refusal);
    assertEquals(List.of(), ran);
    assertEquals(Map.of(), gitConfig);
  }

  @Test
  void aBlankAnswerIsNoIdentity() {
    gitConfig.remove("user.email");
    answers.put("Your email", "  ");

    assertEquals(1, init("--handle", "ada"));

    assertEquals(
        "This box has no git user.email set, so a project here can't take on your identity."
            + " Re-run with --email \"...\".",
        refusal);
    assertEquals(List.of(), ran);
  }

  @Command(name = "hanging")
  static final class Hanging implements Runnable {
    @Override
    public void run() {
      CliCommand.run(
          () ->
              new ShellExecutor(false)
                  .exec(List.of("sh", "-c", "sleep 30; true"), null, Duration.ofSeconds(1)));
    }
  }

  @Command(name = "refusing")
  static final class Refusing implements Runnable {
    @Spec CommandSpec spec;

    @Override
    public void run() {
      CliCommand.run(
          () -> {
            throw new IllegalStateException("host setup refused.");
          });
    }
  }

  @Test
  @EnabledOnOs(OS.LINUX)
  void aHostStepThatTimesOutSaysWhyInOneSentenceAndLeavesItsDiagnosisInTheInitLog()
      throws Exception {
    var log = tempDir.resolve("log/init.log");
    var probes =
        new ScriptedShellExecutor()
            .onOk("lslocks", "COMMAND PID TYPE MODE PATH\n")
            .on("systemctl is-active", new ShellExec.Result(3, "inactive\n", ""))
            .onOk("getent passwd sail");
    var diagnosis = new StepTimeoutDiagnosis(probes, log, Duration.ofSeconds(1));
    var originalErr = System.err;
    var err = new ByteArrayOutputStream();
    System.setErr(new PrintStream(err, true, StandardCharsets.UTF_8));
    try {
      var init =
          new CommandLine(
              new InitCommand(
                  () ->
                      new InitCommand.Box(
                          root,
                          sudoUser,
                          () -> hostConfig,
                          () -> database,
                          this::homeOf,
                          identity,
                          answers::get,
                          OperatorCommand.PLAIN,
                          (command, args) -> InitCommand.runCommand(new Hanging(), diagnosis))));
      init.setExecutionExceptionHandler((failure, line, parsed) -> Main.report(failure, line));

      assertEquals(1, init.execute("--handle", "ada", "--name", "Ada", "--email", "ada@x.dev"));
    } finally {
      System.setErr(originalErr);
    }

    var lines = err.toString(StandardCharsets.UTF_8).lines().toList();
    assertEquals(3, lines.size(), String.join("\n", lines));
    assertEquals("  ✗ Command timed out after 1s: sh -c sleep 30; true", lines.get(0));
    assertTrue(
        lines
            .get(1)
            .matches("    At the timeout the step was still running sleep \\(pid \\d+, sleeping.*"),
        lines.get(1));
    assertTrue(
        lines
            .get(1)
            .endsWith(
                "; just after it, getent passwd sail answered and systemd-userdbd was inactive;"
                    + " the step's processes and this box's file locks are in "
                    + log
                    + "."),
        lines.get(1));
    assertEquals(
        "  ✗ Setup stopped at the step marked ✗ above. Fix the cause above and re-run: sail init"
            + " --handle ada --name Ada --email ada@x.dev",
        lines.get(2));
    var written = Files.readString(log);
    assertTrue(written.contains("Command timed out after 1s: sh -c sleep 30; true"), written);
    assertTrue(written.contains("sleep 30"), written);
  }

  @Test
  void aStepsRefusalIsPrintedOnceWithNoTraceAndSetupStoppedOnce() {
    var originalErr = System.err;
    var err = new ByteArrayOutputStream();
    System.setErr(new PrintStream(err, true, StandardCharsets.UTF_8));
    try {
      var init =
          new CommandLine(
              new InitCommand(
                  () ->
                      new InitCommand.Box(
                          root,
                          sudoUser,
                          () -> hostConfig,
                          () -> database,
                          this::homeOf,
                          identity,
                          answers::get,
                          OperatorCommand.PLAIN,
                          (command, args) -> InitCommand.runCommand(new Refusing()))));
      init.setExecutionExceptionHandler((failure, line, parsed) -> Main.report(failure, line));

      assertEquals(1, init.execute("--handle", "ada", "--name", "Ada", "--email", "ada@x.dev"));
    } finally {
      System.setErr(originalErr);
    }

    assertEquals(
        "  ✗ host setup refused.\n  ✗ Setup stopped at the step marked ✗ above. Fix the cause"
            + " above and re-run: sail init --handle ada --name Ada --email ada@x.dev\n",
        err.toString(StandardCharsets.UTF_8));
  }
}
