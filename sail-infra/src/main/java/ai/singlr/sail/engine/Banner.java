/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.SailVersion;
import ai.singlr.sail.auth.Passkeys;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.store.FdeSshKeyStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import java.io.PrintStream;
import java.text.NumberFormat;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.function.BooleanSupplier;
import java.util.function.Function;
import java.util.function.IntSupplier;
import java.util.stream.Collectors;
import picocli.CommandLine.Help.Ansi;

/**
 * Renders styled ASCII banners for CLI output. Uses picocli's {@link Ansi#AUTO} for automatic TTY
 * detection — colors when interactive, plain text when piped.
 */
public final class Banner {

  private static final int W = 56;
  private static final int LABEL_COL = 13;

  /** The columns a box fits when sail prints to no terminal, or to one it cannot measure. */
  static final int DEFAULT_COLUMNS = 100;

  /**
   * The columns a box prints to when they are known ahead of measuring, as a test's terminal is;
   * unbound, {@link #columns()} measures the terminal.
   */
  static final ScopedValue<Integer> COLUMNS = ScopedValue.newInstance();

  /** What a row's status indicator takes at its end: a space, the indicator and three spaces. */
  private static final int INDICATOR_COLUMNS = 5;

  /** What a box's line holds beyond its inner width: its indent and its two borders. */
  private static final int BOX_EDGES = 4;

  /** The terminal's columns once measured; 0 until then. */
  private static volatile int measured;

  private Banner() {}

  private static final String BRAND = "\033[1;38;2;252;73;38m";
  private static final String CYAN_BOLD = "\033[1;36m";
  private static final String DIM = "\033[2m";
  private static final String RESET = "\033[0m";
  private static final List<String> WORDMARK =
      List.of(
          "     /\\      ███████╗  █████╗  ██╗ ██╗",
          "    /##\\     ██╔════╝ ██╔══██╗ ██║ ██║",
          "   /####\\    ███████╗ ███████║ ██║ ██║",
          "  /##/\\##\\   ╚════██║ ██╔══██║ ██║ ██║",
          " /##/  \\##\\  ███████║ ██║  ██║ ██║ ███████╗",
          "/__/    \\__\\ ╚══════╝ ╚═╝  ╚═╝ ╚═╝ ╚══════╝");

  /**
   * Replaces picocli's bold-cyan ANSI escape with the SAIL brand color for consistent borders.
   * Picocli only supports named colors, so we post-process its output.
   */
  static String amber(Ansi ansi, String markup) {
    var result = ansi.string(markup);
    if (ansi != Ansi.OFF) {
      result = result.replace(CYAN_BOLD, BRAND);
    }
    return result;
  }

  /** Prints the SAIL ASCII wordmark and version, each line cut where it passes the terminal. */
  public static void printBranding(PrintStream out, Ansi ansi) {
    var width = columns();
    printIntroAnimation(out, ansi, width);
    var useColor = ansi != Ansi.OFF;
    var a = useColor ? BRAND : "";
    var d = useColor ? DIM : "";
    var r = useColor ? RESET : "";
    out.println();
    for (var art : WORDMARK) {
      out.println(Strings.fit("  " + a + art + r, width));
    }
    out.println();
    out.println(
        Strings.fit(
            "  " + d + "Isolated dev environments for AI agents  ·  v" + SailVersion.version() + r,
            width));
    out.println(Strings.fit("  " + d + "https://github.com/standardapplied/sail" + r, width));
  }

  static boolean shouldAnimateBranding(
      Ansi ansi, Map<String, String> env, BooleanSupplier hasConsole) {
    return ansi != Ansi.OFF
        && hasConsole.getAsBoolean()
        && !"1".equals(env.get("SAIL_NO_ANIMATION"))
        && !"true".equalsIgnoreCase(env.get("CI"))
        && !env.containsKey("NO_COLOR")
        && !"dumb".equalsIgnoreCase(env.get("TERM"));
  }

  private static void printIntroAnimation(PrintStream out, Ansi ansi, int width) {
    if (!shouldAnimateBranding(ansi, System.getenv(), () -> System.console() != null)) {
      return;
    }

    var frames =
        List.of(
            "      /|   setting course",
            "     /_|   raising sail",
            "    /__|   catching wind",
            "   /___|   SAIL ready");
    var useColor = ansi != Ansi.OFF;
    var color = useColor ? BRAND : "";
    var reset = useColor ? RESET : "";
    for (var frame : frames) {
      out.print("\r" + Strings.fit("  " + color + frame + reset, width - 1));
      out.flush();
      sleepAnimationFrame();
    }
    out.print("\r" + " ".repeat(Math.max(0, width - 1)) + "\r");
    out.flush();
  }

  private static void sleepAnimationFrame() {
    try {
      Thread.sleep(90);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  /** Prints the host detection banner to stdout with auto ANSI detection. */
  public static void printHostDetection(HostDetector.HostInfo info) {
    printHostDetection(info, System.out, Ansi.AUTO);
  }

  /** Prints the host detection banner to the given stream with the given ANSI mode. */
  public static void printHostDetection(HostDetector.HostInfo info, PrintStream out, Ansi ansi) {
    var mem = NumberFormat.getNumberInstance(Locale.US).format(info.memoryMb()) + " MB";
    var host = Objects.requireNonNullElse(info.hostname(), "");
    var os = Objects.requireNonNullElse(info.osPrettyName(), "");
    var cpu =
        info.cores() == info.threads()
            ? info.threads() + " cores"
            : info.cores() + " cores / " + info.threads() + " threads";
    var check = info.supported() ? "\u2713" : "\u2717";
    var checkStyle = info.supported() ? "bold,green" : "bold,red";

    var supportText = "Supported:   Ubuntu 24.04+";
    var w = W;
    w = Math.max(w, rowWidth("Hostname:", host));
    w = Math.max(w, rowWidth("OS:", os) + INDICATOR_COLUMNS);
    w = Math.max(w, rowWidth("CPU:", cpu));
    w = Math.max(w, rowWidth("RAM:", mem));
    w = Math.max(w, 2 + supportText.length());
    w = boxWidth(w);

    out.println();

    topBorder(out, ansi, w, " Host Detection ");

    emptyRow(out, ansi, w);
    labelRow(out, ansi, w, "Hostname:", host, null, null);
    labelRow(out, ansi, w, "OS:", os, check, checkStyle);
    labelRow(out, ansi, w, "CPU:", cpu, null, null);
    labelRow(out, ansi, w, "RAM:", mem, null, null);
    emptyRow(out, ansi, w);

    var support = Strings.fit(supportText, w - 2);
    boxLine(out, ansi, w, "  @|faint " + support + "|@", 2 + Strings.columns(support));

    emptyRow(out, ansi, w);

    bottomBorder(out, ansi, w);
    out.println();
  }

  /** Returns a formatted provisioning step progress line. */
  public static String stepLine(int step, int total, String description, Ansi ansi) {
    return amber(ansi, "  @|bold [" + step + "/" + total + "]|@ " + description);
  }

  /** Returns a formatted provisioning step completion line. */
  public static String stepDoneLine(int step, int total, String detail, Ansi ansi) {
    return amber(ansi, "  @|bold [" + step + "/" + total + "]|@ @|green \u2713|@ " + detail);
  }

  /**
   * A step that failed, named without its trailing ellipsis: its reason follows on its own line.
   */
  public static String stepFailedLine(int step, int total, String description, Ansi ansi) {
    var name =
        description.endsWith("...")
            ? description.substring(0, description.length() - 3)
            : description;
    return amber(ansi, "  @|bold [" + step + "/" + total + "]|@ @|bold,red \u2717|@ " + name);
  }

  /** Returns a formatted error line. */
  public static String errorLine(String message, Ansi ansi) {
    return amber(ansi, "  @|bold,red \u2717|@ " + message);
  }

  /** Returns a formatted warning line: the command carries on, the engineer should still act. */
  public static String warnLine(String message, Ansi ansi) {
    return amber(ansi, "  @|yellow \u26a0|@ " + message);
  }

  /** Prints the unsupported OS message. */
  public static void printUnsupported(HostDetector.HostInfo info, PrintStream out, Ansi ansi) {
    printLine(
        out, ansi, "  @|bold,red \u2717 Unsupported operating system:|@ " + info.osPrettyName());
    printLine(out, ansi, "    @|faint SAIL currently supports:|@ @|bold Ubuntu 24.04+|@");
  }

  /** Prints prerequisite check results — ✓ for present, ✗ for missing. */
  public static void printPrerequisites(
      PrerequisiteChecker.CheckResult result, PrintStream out, Ansi ansi) {
    out.println();
    printLine(out, ansi, "  @|bold Checking prerequisites...|@");
    for (var p : result.present()) {
      printLine(
          out,
          ansi,
          "    @|green \u2713|@ "
              + String.format("%-12s", p.command())
              + "@|faint "
              + p.reason()
              + "|@");
    }
    for (var p : result.missing()) {
      printLine(
          out,
          ansi,
          "    @|bold,red \u2717|@ "
              + String.format("%-12s", p.command())
              + "@|faint "
              + p.reason()
              + "|@");
    }
    out.println();
  }

  /** Prints the missing prerequisites summary with the install command. */
  public static void printMissingPrerequisites(
      List<PrerequisiteChecker.Prerequisite> missing, PrintStream out, Ansi ansi) {
    var commands =
        missing.stream()
            .map(PrerequisiteChecker.Prerequisite::command)
            .collect(Collectors.joining(", "));
    var packages =
        missing.stream()
            .filter(p -> p.pkg() != null)
            .map(PrerequisiteChecker.Prerequisite::pkg)
            .collect(Collectors.joining(" "));

    printLine(out, ansi, "  @|bold,red Missing commands:|@ " + commands);
    if (!packages.isEmpty()) {
      printLine(
          out, ansi, "  @|faint Install with:|@ @|bold apt-get install -y " + packages + "|@");
    }
    out.println();
  }

  /** Returns a formatted provisioning step skipped line. */
  public static String stepSkippedLine(int step, int total, String detail, Ansi ansi) {
    return amber(ansi, "  @|bold [" + step + "/" + total + "]|@ @|faint \u2192 " + detail + "|@");
  }

  /** Prints a bordered project summary box showing key configuration values. */
  public static void printProjectSummary(ProjectDefinition config, PrintStream out, Ansi ansi) {
    var pkgCount = config.packages() != null ? config.packages().size() : 0;

    var w = W;
    w = Math.max(w, rowWidth("Name:", config.name()));
    w = Math.max(w, rowWidth("Image:", Objects.requireNonNullElse(config.image(), "default")));
    if (config.resources() != null) {
      w = Math.max(w, rowWidth("CPU:", config.resources().cpu() + " cores"));
      w = Math.max(w, rowWidth("Memory:", config.resources().memory()));
      w = Math.max(w, rowWidth("Disk:", config.resources().disk()));
    }
    w = Math.max(w, rowWidth("Packages:", pkgCount + " user + 5 baseline"));
    if (config.repos() != null && !config.repos().isEmpty()) {
      w = Math.max(w, rowWidth("Repos:", config.repos().size() + " repositories"));
    }
    w = boxWidth(w);

    out.println();
    topBorder(out, ansi, w, " Project ");

    emptyRow(out, ansi, w);
    labelRow(out, ansi, w, "Name:", config.name(), null, null);
    labelRow(
        out, ansi, w, "Image:", Objects.requireNonNullElse(config.image(), "default"), null, null);
    if (config.resources() != null) {
      labelRow(out, ansi, w, "CPU:", config.resources().cpu() + " cores", null, null);
      labelRow(out, ansi, w, "Memory:", config.resources().memory(), null, null);
      labelRow(out, ansi, w, "Disk:", config.resources().disk(), null, null);
    }
    labelRow(out, ansi, w, "Packages:", pkgCount + " user + 5 baseline", null, null);
    labelRow(out, ansi, w, "SSH user:", ProjectDefinition.USER, null, null);
    if (config.repos() != null && !config.repos().isEmpty()) {
      labelRow(out, ansi, w, "Repos:", config.repos().size() + " repositories", null, null);
    }
    emptyRow(out, ansi, w);

    bottomBorder(out, ansi, w);
    out.println();
  }

  /** Prints a detailed project configuration view with live container status. */
  public static void printProjectConfig(
      ProjectDefinition config, ContainerState state, PrintStream out, Ansi ansi) {
    var statusText =
        switch (state) {
          case ContainerState.Running r ->
              r.ipv4() != null ? "Running (" + r.ipv4() + ")" : "Running";
          case ContainerState.Stopped ignored -> "Stopped";
          case ContainerState.Frozen ignored -> "Frozen";
          case ContainerState.NotCreated ignored -> "Not created";
          case ContainerState.Error e -> "Error: " + e.message();
        };

    var w = W;
    w = Math.max(w, rowWidth("Name:", config.name()));
    if (config.description() != null) {
      w = Math.max(w, rowWidth("Description:", config.description()));
    }
    w = Math.max(w, rowWidth("Image:", Objects.requireNonNullElse(config.image(), "default")));
    w = Math.max(w, rowWidth("Status:", statusText));
    if (config.resources() != null) {
      w = Math.max(w, rowWidth("CPU:", config.resources().cpu() + " cores"));
      w = Math.max(w, rowWidth("Memory:", config.resources().memory()));
      w = Math.max(w, rowWidth("Disk:", config.resources().disk()));
    }
    if (config.runtimes() != null) {
      for (var entry : config.runtimes().entries().entrySet()) {
        w = Math.max(w, rowWidth(entry.getKey() + ":", runtimeValue(entry.getValue())));
      }
    }
    if (config.repos() != null) {
      for (var repo : config.repos()) {
        var detail = repo.path();
        if (repo.branch() != null) detail += " (" + repo.branch() + ")";
        w = Math.max(w, rowWidth("Repo:", detail));
      }
    }
    if (config.services() != null) {
      for (var entry : config.services().entrySet()) {
        w = Math.max(w, rowWidth("Service:", serviceValue(entry)));
      }
    }
    if (config.agent() != null) {
      w = Math.max(w, rowWidth("Agent:", Objects.requireNonNullElse(config.agent().type(), "-")));
      w = Math.max(w, rowWidth("Auto-branch:", String.valueOf(config.agent().autoBranch())));
    }
    w = boxWidth(w);

    out.println();
    topBorder(out, ansi, w, " Project: " + config.name() + " ");

    emptyRow(out, ansi, w);
    labelRow(out, ansi, w, "Name:", config.name(), null, null);
    if (config.description() != null) {
      labelRow(out, ansi, w, "Description:", config.description(), null, null);
    }
    labelRow(
        out, ansi, w, "Image:", Objects.requireNonNullElse(config.image(), "default"), null, null);
    emptyRow(out, ansi, w);

    if (config.resources() != null) {
      labelRow(out, ansi, w, "CPU:", config.resources().cpu() + " cores", null, null);
      labelRow(out, ansi, w, "Memory:", config.resources().memory(), null, null);
      labelRow(out, ansi, w, "Disk:", config.resources().disk(), null, null);
      emptyRow(out, ansi, w);
    }

    labelRow(out, ansi, w, "Status:", statusText, null, null);
    emptyRow(out, ansi, w);

    if (config.runtimes() != null && !config.runtimes().isEmpty()) {
      for (var entry : config.runtimes().entries().entrySet()) {
        labelRow(out, ansi, w, entry.getKey() + ":", runtimeValue(entry.getValue()), null, null);
      }
      emptyRow(out, ansi, w);
    }

    if (config.repos() != null && !config.repos().isEmpty()) {
      for (var repo : config.repos()) {
        var detail = repo.path();
        if (repo.branch() != null) {
          detail += " (" + repo.branch() + ")";
        }
        labelRow(out, ansi, w, "Repo:", detail, null, null);
      }
      emptyRow(out, ansi, w);
    }

    if (config.services() != null && !config.services().isEmpty()) {
      for (var entry : config.services().entrySet()) {
        labelRow(out, ansi, w, "Service:", serviceValue(entry), null, null);
      }
      emptyRow(out, ansi, w);
    }

    if (config.agent() != null) {
      labelRow(
          out,
          ansi,
          w,
          "Agent:",
          Objects.requireNonNullElse(config.agent().type(), "-"),
          null,
          null);
      labelRow(
          out, ansi, w, "Auto-branch:", String.valueOf(config.agent().autoBranch()), null, null);
      emptyRow(out, ansi, w);
    }

    labelRow(out, ansi, w, "SSH user:", ProjectDefinition.USER, null, null);
    emptyRow(out, ansi, w);

    bottomBorder(out, ansi, w);
    out.println();
  }

  /** Prints the project creation success message with the connect hint. */
  public static void printProjectCreated(
      String name, OperatorCommand operator, PrintStream out, Ansi ansi) {
    printLine(out, ansi, "  @|bold,green \u2713 Project " + name + " created.|@");
    printConnect(name, operator, out, ansi);
  }

  /**
   * Prints the SSH config snippet that the user should add to {@code ~/.ssh/config} on their Mac.
   * This is the same output as {@code sail project connect} but printed inline after project
   * creation. The jump host is aliased {@code boxHost}, this box's hostname.
   */
  public static void printSshConfig(
      String name,
      String boxHost,
      String serverIp,
      String serverUser,
      String containerIp,
      String identityFile,
      OperatorCommand operator,
      PrintStream out,
      Ansi ansi) {
    var alias = projectSshAlias(name, boxHost);
    out.println();
    printLine(out, ansi, "    @|faint # Add to ~/.ssh/config on your Mac:|@");
    out.println();
    printLine(out, ansi, "    @|faint Host " + boxHost + "|@");
    printLine(out, ansi, "    @|faint     HostName " + serverIp + "|@");
    printLine(out, ansi, "    @|faint     User " + serverUser + "|@");
    printLine(out, ansi, "    @|faint     IdentityFile " + identityFile + "|@");
    out.println();
    printLine(out, ansi, "    @|faint Host " + alias + "|@");
    printLine(out, ansi, "    @|faint     HostName " + containerIp + "|@");
    printLine(out, ansi, "    @|faint     User dev|@");
    printLine(out, ansi, "    @|faint     ProxyJump " + boxHost + "|@");
    printLine(out, ansi, "    @|faint     IdentityFile " + identityFile + "|@");
    out.println();
    printLine(out, ansi, "    @|bold \u2192 SSH:|@     ssh " + alias);
    printLine(
        out,
        ansi,
        "    @|bold \u2192 Template:|@ " + operator.sail("project template build " + name));
  }

  /**
   * The alias a project's container is reached by: its name, unless that is the box's own alias,
   * which ssh would read as one host and jump the container through itself.
   */
  public static String projectSshAlias(String name, String boxHost) {
    return name.equalsIgnoreCase(boxHost) ? name + ".project" : name;
  }

  /** Prints resume information when a prior incomplete provisioning run is detected. */
  public static void printResumeInfo(ProvisionState state, PrintStream out, Ansi ansi) {
    out.println();
    printLine(out, ansi, "  @|yellow Resuming incomplete provisioning|@");
    if (state.completedPhase() != null) {
      printLine(out, ansi, "    @|faint Last completed:|@ " + state.completedPhase());
    }
    if (state.error() != null) {
      printLine(
          out,
          ansi,
          "    @|faint Prior failure:|@  "
              + state.error().failedPhase()
              + " \u2014 "
              + state.error().message());
    }
    out.println();
  }

  /** Prints the template hint after a project is created. */
  public static void printConnect(
      String name, OperatorCommand operator, PrintStream out, Ansi ansi) {
    printLine(
        out,
        ansi,
        "    @|bold \u2192 Template:|@ " + operator.sail("project template build " + name));
  }

  /**
   * Prints SSH tunnel hint for forwarding service ports from the container to localhost. Only
   * prints if there are ports to forward.
   *
   * @param name the container name (used as SSH host)
   * @param ports the list of port numbers to forward
   */
  public static void printSshTunnels(
      String name, String sshUser, List<Integer> ports, PrintStream out, Ansi ansi) {
    if (ports == null || ports.isEmpty()) {
      return;
    }
    var user = Objects.requireNonNullElse(sshUser, "dev");
    var tunnelArgs =
        ports.stream()
            .sorted()
            .map(p -> "-L " + p + ":localhost:" + p)
            .collect(Collectors.joining(" "));
    printLine(
        out,
        ansi,
        "    @|bold \u2192 Ports:|@   ssh "
            + tunnelArgs
            + " "
            + user
            + "@"
            + projectSshAlias(name, HostInfo.hostname())
            + " -N");
  }

  /** Prints the agent auth tunnel hint: forwarding {@code port} for subscription-based login. */
  public static void printAgentAuthTunnel(String name, int port, PrintStream out, Ansi ansi) {
    printLine(
        out,
        ansi,
        "    @|bold \u2192 Agent auth:|@ ssh -N -L "
            + port
            + ":localhost:"
            + port
            + " "
            + projectSshAlias(name, HostInfo.hostname()));
  }

  /** Prints a container status line — green ✓ for running, faint ■ for stopped. */
  public static void printContainerStatus(
      String name, ContainerState state, PrintStream out, Ansi ansi) {
    switch (state) {
      case ContainerState.Running r -> {
        var ip = r.ipv4() != null ? " (" + r.ipv4() + ")" : "";
        printLine(out, ansi, "  @|green \u2713|@ " + name + " is running" + ip);
      }
      case ContainerState.Stopped ignored ->
          printLine(out, ansi, "  @|faint \u25a0 " + name + " is stopped|@");
      case ContainerState.Frozen ignored ->
          printLine(out, ansi, "  @|faint \u25a0 " + name + " is frozen|@");
      case ContainerState.NotCreated ignored ->
          printLine(out, ansi, "  @|faint \u25a0 " + name + " does not exist|@");
      case ContainerState.Error e ->
          printLine(out, ansi, "  @|bold,red \u2717|@ " + name + ": " + e.message());
    }
  }

  /**
   * A project as {@code sail project list} shows it: its name, its channel, its template's current
   * version and its workspaces, each in words ({@code -} for none).
   */
  public record ProjectLine(String name, String channel, String template, String workspaces) {}

  /** Prints a bordered project list table. */
  public static void printProjectTable(List<ProjectLine> projects, PrintStream out, Ansi ansi) {
    var table =
        new TableFormatter(" Projects ", List.of("NAME", "CHANNEL", "TEMPLATE", "WORKSPACES"));
    for (var project : projects) {
      table.addRow(project.name(), project.channel(), project.template(), project.workspaces());
    }
    table.render(out, ansi);
  }

  /** Prints a bordered FDE list table, {@code -} for a scope this box does not hold. */
  public static void printFdeTable(
      List<FdeStore.Fde> fdes,
      Function<String, Optional<ProjectScope>> scopeOf,
      PrintStream out,
      Ansi ansi) {
    var table =
        new TableFormatter(" FDEs ", List.of("HANDLE", "NAME", "EMAIL", "ROLE", "STATUS", "SCOPE"));
    for (var fde : fdes) {
      table.addRow(
          fde.handle(),
          orDash(fde.displayName()),
          orDash(fde.email()),
          fde.role(),
          fde.status(),
          scopeOf.apply(fde.handle()).map(Banner::scopeLabel).orElse("-"));
    }
    table.render(out, ansi);
  }

  /** {@code all}, or how many projects a scoped FDE is granted and their names. */
  static String scopeLabel(ProjectScope scope) {
    if (scope.unrestricted()) {
      return "all";
    }
    var projects = scope.projects();
    return projects.isEmpty() ? "none" : projects.size() + ": " + String.join(", ", projects);
  }

  private static String orDash(String value) {
    return value == null || value.isBlank() ? "-" : value;
  }

  /** Prints a bordered table of an FDE's registered SSH keys. */
  public static void printFdeKeyTable(
      List<FdeSshKeyStore.SshKeyInfo> keys, PrintStream out, Ansi ansi) {
    var table =
        new TableFormatter(" SSH Keys ", List.of("HANDLE", "STATE", "COMMENT", "FINGERPRINT"));
    for (var key : keys) {
      table.addRow(key.fdeHandle(), key.state(), orDash(key.comment()), key.fingerprint());
    }
    table.render(out, ansi);
  }

  /** Prints a bordered table of an FDE's registered passkeys. */
  public static void printFdePasskeyTable(
      List<WebauthnCredentialStore.Credential> credentials,
      String handle,
      PrintStream out,
      Ansi ansi) {
    var table =
        new TableFormatter(
            " Passkeys: " + handle + " ",
            List.of("ID", "LABEL", "AUTHENTICATOR", "CREATED", "LAST USED", "SYNCED"));
    for (var credential : credentials) {
      table.addRow(
          Passkeys.shortId(credential.credentialId()),
          Passkeys.displayLabel(credential),
          Passkeys.authenticatorName(credential.aaguid()),
          datePart(DateTimeUtils.format(credential.createdAt())),
          datePart(DateTimeUtils.format(credential.lastUsedAt())),
          credential.backupState() ? "yes" : "no");
    }
    table.render(out, ansi);
  }

  private static String datePart(String instant) {
    return instant == null || instant.length() < 10 ? "-" : instant.substring(0, 10);
  }

  /** Prints a bordered table of a project's shared files. */
  public static void printProjectFilesTable(
      List<FileStore.FileRow> rows, String project, PrintStream out, Ansi ansi) {
    var table = new TableFormatter(" Files: " + project + " ", List.of("PATH", "SIZE"));
    for (var row : rows) {
      table.addRow(row.path(), row.size() + " B");
    }
    table.render(out, ansi);
  }

  /** Prints a bordered table of a project's agent sessions. */
  public static void printAgentSessionsTable(
      List<Map<String, Object>> sessions, String project, PrintStream out, Ansi ansi) {
    var table =
        new TableFormatter(
            " Agent Sessions: " + project + " ", List.of("STATUS", "AGENT", "SPEC", "STARTED"));
    for (var session : sessions) {
      table.addRow(
          Objects.toString(session.get("status"), "-"),
          Objects.toString(session.get("agent"), "-"),
          Objects.toString(session.get("spec_id"), "-"),
          Objects.toString(session.get("started_at"), "-"));
    }
    table.render(out, ansi);
  }

  /** Prints a success line for container destruction. */
  public static void printProjectDestroyed(String name, PrintStream out, Ansi ansi) {
    printLine(out, ansi, "  @|bold,green \u2713 Project " + name + " destroyed.|@");
  }

  private static final String ADVISORY = "Disk limits on a dir pool are advisory";

  /**
   * Prints a bordered host status box showing server info, each storage pool, and container
   * summary. A pool's text may run to several lines, the first its "Pool:" row and each further one
   * a row of its own under it. The Incus version is the one installed now, not the one {@code
   * host.yaml} recorded at init; {@code incusUpgrade}, the command that moves it, has a row of its
   * own when there is one, so neither is cut to fit.
   */
  public static void printHostStatus(
      HostYaml hostYaml,
      String incusVersion,
      String incusUpgrade,
      HostDetector.HostInfo hostInfo,
      List<String> pools,
      boolean advisory,
      String containers,
      PrintStream out,
      Ansi ansi) {
    var hostname = Objects.requireNonNullElse(hostInfo.hostname(), "");
    var osName = Objects.requireNonNullElse(hostInfo.osPrettyName(), "");
    var cpu =
        hostInfo.cores() == hostInfo.threads()
            ? hostInfo.threads() + " cores"
            : hostInfo.cores() + " cores / " + hostInfo.threads() + " threads";
    var mem = NumberFormat.getNumberInstance(Locale.US).format(hostInfo.memoryMb()) + " MB";

    var w = W;
    w = Math.max(w, rowWidth("Hostname:", hostname));
    w = Math.max(w, rowWidth("OS:", osName));
    w = Math.max(w, rowWidth("CPU:", cpu));
    w = Math.max(w, rowWidth("RAM:", mem));
    w = Math.max(w, rowWidth("Containers:", containers));
    w = Math.max(w, rowWidth("Incus:", incusVersion));
    if (incusUpgrade != null) {
      w = Math.max(w, rowWidth("Upgrade:", incusUpgrade));
    }
    w = Math.max(w, rowWidth("Initialized:", formatTimestamp(hostYaml.initializedAt())));

    for (var pool : pools) {
      for (var line : pool.lines().toList()) {
        w = Math.max(w, rowWidth("Pool:", line));
      }
    }
    if (advisory) {
      w = Math.max(w, rowWidth("Note:", ADVISORY));
    }
    w = boxWidth(w);

    out.println();
    topBorder(out, ansi, w, " Host Status ");

    emptyRow(out, ansi, w);
    labelRow(out, ansi, w, "Hostname:", hostname, null, null);
    labelRow(out, ansi, w, "OS:", osName, null, null);
    labelRow(out, ansi, w, "CPU:", cpu, null, null);
    labelRow(out, ansi, w, "RAM:", mem, null, null);
    emptyRow(out, ansi, w);

    for (var pool : pools) {
      var lines = pool.lines().toList();
      for (var i = 0; i < lines.size(); i++) {
        labelRow(out, ansi, w, i == 0 ? "Pool:" : "", lines.get(i), null, null);
      }
    }
    if (advisory) {
      labelRow(out, ansi, w, "Note:", ADVISORY, null, null);
    }
    emptyRow(out, ansi, w);

    labelRow(out, ansi, w, "Incus:", incusVersion, null, null);
    if (incusUpgrade != null) {
      labelRow(out, ansi, w, "Upgrade:", incusUpgrade, null, null);
    }
    labelRow(out, ansi, w, "Initialized:", formatTimestamp(hostYaml.initializedAt()), null, null);
    emptyRow(out, ansi, w);

    labelRow(out, ansi, w, "Containers:", containers, null, null);
    emptyRow(out, ansi, w);

    bottomBorder(out, ansi, w);
    out.println();
  }

  /** Prints a bordered Podman service table for a project container. */
  @SuppressWarnings("unchecked")
  public static void printPodmanTable(
      String containerName, List<Map<String, Object>> services, PrintStream out, Ansi ansi) {
    var table =
        new TableFormatter(" Services: " + containerName + " ", List.of("NAME", "IMAGE", "STATUS"));
    for (var svc : services) {
      var names = svc.get("Names");
      String name;
      if (names instanceof List<?> nameList && !nameList.isEmpty()) {
        name = String.valueOf(nameList.getFirst());
      } else if (names instanceof String s) {
        name = s;
      } else {
        name = Objects.toString(svc.get("Name"), "?");
      }
      var image = Objects.toString(svc.get("Image"), "?");
      if (image.length() > 20) {
        image = image.substring(0, 17) + "...";
      }
      var status = Objects.toString(svc.get("Status"), Objects.toString(svc.get("State"), "?"));
      table.addRow(name, image, status);
    }
    table.render(out, ansi);
  }

  /**
   * Strips the boilerplate prelude that {@code DispatchCommand.buildTaskPrompt} prepends to spec
   * dispatches and returns just the human-readable spec title. For ad-hoc tasks that do not start
   * with the dispatch prelude, the raw text is returned (truncated to 60 chars). Visible for tests.
   */
  static String prettifyTask(String raw) {
    if (raw == null) {
      return "";
    }
    var trimmed = raw.strip();
    if (trimmed.isEmpty()) {
      return "";
    }
    if (trimmed.startsWith("Your current spec: \"")) {
      var openQuote = trimmed.indexOf('"');
      var closeQuote = trimmed.indexOf('"', openQuote + 1);
      if (openQuote >= 0 && closeQuote > openQuote) {
        return trimmed.substring(openQuote + 1, closeQuote);
      }
    }
    return trimmed.length() > 60 ? trimmed.substring(0, 60) + "..." : trimmed;
  }

  /**
   * Formats the elapsed time between an ISO 8601 timestamp and {@code now} as a short
   * human-readable duration: {@code 12s}, {@code 4m 31s}, {@code 2h 14m}, or {@code 3d 5h}. Returns
   * an empty string when the timestamp is missing or unparseable. Visible for tests.
   */
  static String formatElapsed(String startedAtIso, Instant now) {
    if (Strings.isBlank(startedAtIso) || now == null) {
      return "";
    }
    Instant start;
    try {
      start = Instant.parse(startedAtIso);
    } catch (Exception e) {
      return "";
    }
    var d = Duration.between(start, now);
    if (d.isNegative()) {
      d = Duration.ZERO;
    }
    var total = d.getSeconds();
    if (total < 60) {
      return total + "s";
    }
    if (total < 3600) {
      return (total / 60) + "m " + (total % 60) + "s";
    }
    if (total < 86400) {
      return (total / 3600) + "h " + ((total % 3600) / 60) + "m";
    }
    return (total / 86400) + "d " + ((total % 86400) / 3600) + "h";
  }

  /**
   * Formats an ISO 8601 timestamp to a shorter display form. Extracts the date and time portion,
   * truncating fractional seconds and timezone.
   */
  private static String formatTimestamp(String iso) {
    if (iso == null) {
      return "-";
    }
    var t = iso.indexOf('T');
    if (t < 0) {
      return iso;
    }
    var date = iso.substring(0, t);
    var timeEnd = iso.length();
    for (var i = t + 1; i < iso.length(); i++) {
      var ch = iso.charAt(i);
      if (ch == '.' || ch == 'Z' || ch == '+' || ch == '-') {
        timeEnd = i;
        break;
      }
    }
    return date + " " + iso.substring(t + 1, timeEnd);
  }

  /** Prints a yellow overcommit warning with resource totals. */
  public static void printOvercommitWarning(
      ResourceChecker.OvercommitStatus status,
      OperatorCommand operator,
      PrintStream out,
      Ansi ansi) {
    if (!status.isOvercommitted()) {
      return;
    }
    out.println();
    var sb = new StringBuilder("  @|bold,yellow \u26a0 Overcommit warning:|@ ");
    if (status.cpuOvercommitted()) {
      sb.append("CPU ")
          .append(status.allocatedCpu())
          .append("/")
          .append(status.hostThreads())
          .append(" threads");
    }
    if (status.cpuOvercommitted() && status.memoryOvercommitted()) {
      sb.append(", ");
    }
    if (status.memoryOvercommitted()) {
      sb.append("Memory ")
          .append(status.allocatedMemoryMb() / 1024)
          .append("GB/")
          .append(status.hostMemoryMb() / 1024)
          .append("GB");
    }
    printLine(out, ansi, sb.toString());
    printLine(
        out,
        ansi,
        "    @|faint Use '"
            + operator.sail("project workspace stop <project> <workspace>")
            + "' to stop workspaces and free resources.|@");
  }

  /**
   * Prints a label-value row with optional status indicator. All padding is computed on the columns
   * the text spans so borders always align regardless of ANSI markup, and a label or value that
   * would pass the border is cut with "…".
   *
   * <p>Layout: │ Label: value ✓ │
   */
  private static void labelRow(
      PrintStream out,
      Ansi ansi,
      int width,
      String label,
      String value,
      String indicator,
      String style) {
    var marked = indicator != null && width - 2 >= INDICATOR_COLUMNS;
    var room = width - 2 - (marked ? INDICATOR_COLUMNS : 0);
    var head = Strings.fit(label, room);
    var gap = " ".repeat(Math.max(1, LABEL_COL - label.length()));
    var tail = Strings.fit(gap + value, room - Strings.columns(head));
    var pad = " ".repeat(Math.max(0, room - Strings.columns(head) - Strings.columns(tail)));
    var mark = marked ? " @|" + style + " " + indicator + "|@   " : "";
    boxLine(out, ansi, width, "  @|bold " + head + "|@" + tail + pad + mark, width);
  }

  static void emptyRow(PrintStream out, Ansi ansi, int width) {
    boxLine(out, ansi, width, "", 0);
  }

  /** A box's line: {@code markup}, which spans {@code shown} columns, padded to {@code width}. */
  static void boxLine(PrintStream out, Ansi ansi, int width, String markup, int shown) {
    printBoxed(
        out,
        ansi,
        width,
        "  @|bold,cyan \u2502|@"
            + markup
            + " ".repeat(Math.max(0, width - shown))
            + "@|bold,cyan \u2502|@");
  }

  /** A box's top border, {@code width} wide inside, naming {@code title} or as much as fits. */
  static void topBorder(PrintStream out, Ansi ansi, int width, String title) {
    var name = Strings.fit(title, width - 2);
    printBoxed(
        out,
        ansi,
        width,
        "  @|bold,cyan \u256d\u2500"
            + name
            + "\u2500".repeat(Math.max(0, width - 1 - Strings.columns(name)))
            + "\u256e|@");
  }

  static void bottomBorder(PrintStream out, Ansi ansi, int width) {
    printBoxed(
        out,
        ansi,
        width,
        "  @|bold,cyan \u2570" + "\u2500".repeat(Math.max(0, width)) + "\u256f|@");
  }

  /**
   * Prints a line outside any box as one line, whole. It carries a command, a path or a branch the
   * operator copies, which a cut would leave unrunnable; a terminal narrower than it wraps it, and
   * no border falls apart.
   */
  private static void printLine(PrintStream out, Ansi ansi, String markup) {
    out.println(Strings.oneLine(amber(ansi, markup)));
  }

  /**
   * Prints a line of a box {@code width} wide inside, cut where it passes the box's edge: a box
   * narrowed below what its indent, borders and text need, in a terminal only a few columns wide,
   * prints as much of each line as the terminal holds.
   */
  private static void printBoxed(PrintStream out, Ansi ansi, int width, String markup) {
    out.println(Strings.fit(amber(ansi, markup), width + BOX_EDGES));
  }

  /**
   * The inner width of a box whose widest row needs {@code natural}: that, unless the terminal is
   * narrower, when the box spans the terminal and its rows cut what overflows.
   */
  static int boxWidth(int natural) {
    return Math.min(natural, columns() - BOX_EDGES);
  }

  /**
   * The columns of the terminal sail prints to: {@link #COLUMNS} where it is bound, else the
   * terminal stdout reaches, measured through {@code /dev/tty}, or {@link #DEFAULT_COLUMNS} when
   * stdout is a pipe or a file. Stdout is the test, not stdin, so a command fed a heredoc or {@code
   * </dev/null} still fits the terminal it prints to. Measured once per process, two shell-outs, so
   * a report of twenty lines asks once.
   */
  static int columns() {
    if (COLUMNS.isBound()) {
      return COLUMNS.get();
    }
    if (measured == 0) {
      measured = columns(Stty.printsToTerminal(), () -> Stty.size(new int[] {0, 0})[1]);
    }
    return measured;
  }

  /**
   * {@link #columns()} given whether stdout reaches a {@code terminal} and that terminal's width.
   */
  static int columns(boolean terminal, IntSupplier ttyColumns) {
    var measured = terminal ? ttyColumns.getAsInt() : 0;
    return measured > 0 ? measured : DEFAULT_COLUMNS;
  }

  /** Returns the width needed for a label-value pair (2 leading spaces + label + gap + value). */
  private static int rowWidth(String label, String value) {
    var gap = LABEL_COL - label.length();
    if (gap < 1) gap = 1;
    return 2 + label.length() + gap + Strings.columns(value);
  }

  private static String runtimeValue(ProjectDefinition.Runtime runtime) {
    if (runtime.version() != null) {
      return runtime.version();
    }
    return runtime.isApt() ? "apt" : "script";
  }

  private static String serviceValue(Map.Entry<String, ProjectDefinition.Service> entry) {
    var ports =
        entry.getValue().ports() != null && !entry.getValue().ports().isEmpty()
            ? " ("
                + entry.getValue().ports().stream()
                    .map(String::valueOf)
                    .collect(Collectors.joining(", "))
                + ")"
            : "";
    return entry.getKey() + ports;
  }
}
