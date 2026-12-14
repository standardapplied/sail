/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.Main;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.LocalIdentity;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.SystemdServiceInstaller;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Optional;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Model.CommandSpec;
import picocli.CommandLine.Option;
import picocli.CommandLine.Spec;

/**
 * One command to bring a box fully online. It converges from whatever state the box is in — fresh,
 * or already partly set up — doing only what is missing, so it is safe to re-run. It provisions the
 * container host, installs and starts {@code sail-api}, sets up SSH identity, writes the operator's
 * handle to {@code host.yaml}, and enrols the operator as an admin FDE.
 *
 * <p>The step sequence is decided by {@link InitPlan}; this class only runs each step. The box it
 * sets up is root's: sail-api is always the system service, whoever invoked {@code sudo}, and no
 * step runs as another account.
 */
@Command(
    name = "init",
    description = "Set up this box in one step.",
    mixinStandardHelpOptions = true)
public final class InitCommand implements Runnable {

  @Spec private CommandSpec spec;

  @Option(
      names = "--handle",
      description = "Your FDE handle: this box's operator, added as admin (else prompted).")
  private String handle;

  @Option(
      names = "--name",
      description =
          "Your full name: this box's git user.name when it has none, and your roster name"
              + " (else prompted).")
  private String fullName;

  @Option(
      names = "--email",
      description =
          "Your email: this box's git user.email when it has none, and your roster email"
              + " (else prompted).")
  private String email;

  private final Supplier<Box> box;

  public InitCommand() {
    this(Box::here);
  }

  InitCommand(Supplier<Box> box) {
    this.box = box;
  }

  /**
   * What init reads from this box and how it runs a step. A test scripts the steps and puts the
   * homes under a temporary directory.
   */
  record Box(
      boolean root,
      String sudoUser,
      Supplier<Path> hostConfig,
      Supplier<Path> database,
      Function<String, Path> homeOf,
      LocalIdentity identity,
      Prompt prompt,
      OperatorCommand operator,
      Steps steps) {

    static Box here() {
      var operator = OperatorCommand.here();
      return new Box(
          SailPaths.isRoot(),
          System.getenv("SUDO_USER"),
          SailPaths::hostConfigPath,
          SailPaths::controlPlaneDb,
          SailPaths::accountHome,
          LocalIdentity.detect(),
          InitCommand::ask,
          operator,
          InitCommand::runCommand);
    }
  }

  /** Asks the operator for {@code label}, answering {@code null} when there is no terminal. */
  @FunctionalInterface
  interface Prompt {
    String ask(String label);
  }

  /** Runs one granular command with its arguments, answering whether it succeeded. */
  @FunctionalInterface
  interface Steps {
    boolean run(Object command, String... args);
  }

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  private void execute() throws Exception {
    var box = this.box.get();
    requireRoot(box.root());
    requireNoUserService(box.sudoUser(), box.homeOf());
    var provisioned = Files.exists(box.hostConfig().get());
    var fde = operatorHandle(box, provisioned);
    var name = gitChoice(box, LocalIdentity.GitField.NAME, fullName, "Your full name", "--name");
    var mail = gitChoice(box, LocalIdentity.GitField.EMAIL, email, "Your email", "--email");
    var roster = roster(box.identity(), name, mail);

    System.out.println(Ansi.AUTO.string("  @|bold Setting up this box...|@"));
    if (provisioned) {
      System.out.println(Ansi.AUTO.string("  @|faint Host already provisioned — skipping.|@"));
    }
    for (var step : InitPlan.plan(provisioned)) {
      if (!runStep(step, box, fde, roster.name(), roster.email())) {
        throw new IllegalStateException(
            "Setup stopped at the step marked ✗ above. Fix the cause above and re-run: "
                + box.operator().sail(RootRequired.typed(spec).line()));
      }
    }
    name.adopt(box.identity());
    mail.adopt(box.identity());
    printNextSteps(box.operator());
  }

  private String operatorHandle(Box box, boolean provisioned) throws Exception {
    var held =
        provisioned ? HostYaml.fromMap(YamlUtil.parseFile(box.hostConfig().get())).handle() : null;
    var given = Strings.isNotBlank(handle) ? handle : held;
    var chosen = Strings.isNotBlank(given) ? given : box.prompt().ask("Your FDE handle");
    if (Strings.isBlank(chosen)) {
      throw new IllegalStateException(
          "This box's operator needs an FDE handle. Re-run with --handle <handle>.");
    }
    var fde = chosen.strip();
    NameValidator.requireValidFdeHandle(fde);
    if (Strings.isNotBlank(held) && !held.equals(fde)) {
      throw new IllegalStateException(
          "This box is already configured for FDE '"
              + held
              + "', not '"
              + fde
              + "'. Change it with '"
              + box.operator().sail("host config set handle " + fde)
              + "'.");
    }
    return fde;
  }

  private static GitChoice gitChoice(
      Box box, LocalIdentity.GitField field, String flag, String label, String option) {
    if (box.identity().gitValue(field).isPresent()) {
      return new GitChoice(field, flag, false);
    }
    var chosen = Strings.isNotBlank(flag) ? flag : box.prompt().ask(label);
    if (Strings.isBlank(chosen)) {
      throw new IllegalStateException(
          "This box has no git "
              + field.key()
              + " set, so a project here can't take on your identity. Re-run with "
              + option
              + " \"...\".");
    }
    return new GitChoice(field, chosen.strip(), true);
  }

  private record GitChoice(LocalIdentity.GitField field, String value, boolean unset) {
    void adopt(LocalIdentity identity) throws Exception {
      if (unset) {
        identity.adoptGit(field, value);
      }
    }

    String orHeld(LocalIdentity identity) {
      return Strings.isNotBlank(value) ? value.strip() : identity.gitValue(field).orElse(null);
    }
  }

  private record Roster(String name, String email) {}

  private static Roster roster(LocalIdentity identity, GitChoice name, GitChoice mail) {
    var rosterName = name.orHeld(identity);
    var rosterMail = mail.orHeld(identity);
    requireValid(rosterName, NameValidator::requireValidDisplayName, "--name");
    requireValid(rosterMail, NameValidator::requireValidEmail, "--email");
    return new Roster(rosterName, rosterMail);
  }

  private static void requireValid(String value, Consumer<String> rule, String option) {
    try {
      rule.accept(value);
    } catch (IllegalArgumentException e) {
      throw new IllegalArgumentException(
          e.getMessage() + " Re-run with " + option + " \"...\".", e);
    }
  }

  private static String ask(String label) {
    if (!ConsoleHelper.hasConsole()) {
      return null;
    }
    System.out.print(Ansi.AUTO.string("  " + label + "? "));
    return ConsoleHelper.readLine();
  }

  private boolean runStep(InitPlan.Step step, Box box, String fde, String name, String mail)
      throws Exception {
    return switch (step) {
      case PROVISION -> box.steps().run(HostInitCommand.initStep(), "--yes");
      case INSTALL_API_SYSTEM -> box.steps().run(new HostServiceInstallCommand());
      case SSH_IDENTITY -> box.steps().run(new HostSshIdentityCommand());
      case ENROL_OPERATOR -> enrolOperator(box, fde, name, mail);
    };
  }

  private static boolean enrolOperator(Box box, String fde, String name, String mail)
      throws Exception {
    var config = box.hostConfig().get();
    var db = box.database().get();
    if (Files.exists(config)) {
      HostYaml.rewrite(config, db, existing -> Optional.of(existing.withHandle(fde)));
    }
    System.out.println(Ansi.AUTO.string(FdeCommand.enrol(db, fde, name, mail, box.operator())));
    return true;
  }

  private void requireRoot(boolean root) {
    if (!root) {
      throw RootRequired.refusal(spec);
    }
  }

  /**
   * Refuses a box whose {@code sudo} user already runs sail-api as a user service: the system
   * service init installs would be a second control plane on the same port.
   */
  static void requireNoUserService(String sudoUser, Function<String, Path> homeOf) {
    if (Strings.isBlank(sudoUser) || "root".equals(sudoUser)) {
      return;
    }
    var unit =
        HostServiceInstallers.create(
            new ShellExecutor(false),
            SystemdServiceInstaller.Mode.USER,
            homeOf.apply(sudoUser),
            SailPaths::installedBinary);
    if (unit.isInstalled()) {
      throw new IllegalStateException(
          sudoUser
              + " already runs sail-api as a user service ("
              + unit.serviceFilePath()
              + "), so this box is set up for "
              + sudoUser
              + ": run sail as "
              + sudoUser
              + ", without sudo. To set the box up as root instead, first run '"
              + OperatorCommand.UNPRIVILEGED.sail("host service uninstall")
              + "' as "
              + sudoUser
              + ".");
    }
  }

  private static void printNextSteps(OperatorCommand operator) {
    var out = System.out;
    out.println();
    out.println(Ansi.AUTO.string("  @|bold,green ✓|@ This box is ready."));
    out.println(
        "  Add engineers with '"
            + operator.sail("fde add <handle> --role member")
            + "' and enroll them with '"
            + operator.sail("fde enroll <handle>")
            + "'.");
  }

  /**
   * Runs a step as {@code sail} runs a command, its failure reported by {@link Main#report} once
   * and without a trace, answering whether it succeeded.
   */
  static boolean runCommand(Object command, String... args) {
    return runCommand(command, StepTimeoutDiagnosis.here(), args);
  }

  /**
   * As {@link #runCommand(Object, String...)}, a step that timed out also saying why: its commands
   * list their processes when they time out, for {@code diagnosis} to read.
   */
  static boolean runCommand(Object command, StepTimeoutDiagnosis diagnosis, String... args) {
    var line = SailCommandLine.of(command);
    line.setExecutionExceptionHandler(
        (failure, failed, parsed) -> {
          diagnosis.of(failure).ifPresent(why -> failed.getErr().println("    " + why));
          return Main.report(failure, failed);
        });
    try (var listing = ShellExecutor.listingTimedOutProcesses()) {
      return line.execute(args) == 0;
    }
  }
}
