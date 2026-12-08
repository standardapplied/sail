/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.Spec;
import ai.singlr.sail.config.SpecStatus;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.store.FdeSshKeyStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.function.Consumer;
import org.junit.jupiter.api.Test;
import picocli.CommandLine.Help.Ansi;

class BannerTest {

  private static final HostDetector.HostInfo SUPPORTED =
      new HostDetector.HostInfo(
          "singular-main", "ubuntu", "24.04", "Ubuntu 24.04.1 LTS", 6, 12, 31868, true);

  private static final HostDetector.HostInfo UNSUPPORTED =
      new HostDetector.HostInfo("my-host", "fedora", "41", "Fedora Linux 41", 8, 8, 16384, false);

  @Test
  void bannerContainsHostInfo() {
    var output = renderBanner(SUPPORTED);

    assertTrue(output.contains("singular-main"));
    assertTrue(output.contains("Ubuntu 24.04.1 LTS"));
    assertTrue(output.contains("6 cores / 12 threads"));
    assertTrue(output.contains("31,868 MB"));
    assertTrue(output.contains("Host Detection"));
  }

  @Test
  void fdeTableShowsHeadersDataAndDashesForMissingFields() {
    var out = new ByteArrayOutputStream();
    var fdes =
        List.of(
            new FdeStore.Fde(
                "id1", "uday", "Alex Morgan", "alex@example.com", "admin", "active", Instant.EPOCH),
            new FdeStore.Fde("id2", "mady", null, null, "member", "active", Instant.EPOCH));

    Banner.printFdeTable(
        fdes,
        handle ->
            Optional.of(
                "mady".equals(handle)
                    ? ProjectScope.of(List.of("beta", "alpha"))
                    : ProjectScope.all()),
        new PrintStream(out, true, StandardCharsets.UTF_8),
        Ansi.OFF);
    var text = out.toString(StandardCharsets.UTF_8);

    assertTrue(text.contains("FDEs"));
    assertTrue(text.contains("HANDLE"));
    assertTrue(text.contains("EMAIL"));
    assertTrue(text.contains("STATUS"));
    assertTrue(text.contains("uday"));
    assertTrue(text.contains("Alex Morgan"));
    assertTrue(text.contains("admin"));
    assertTrue(text.contains("mady"));
    assertTrue(text.contains("-"), "missing name/email render as a dash");
    assertTrue(text.contains("SCOPE"));
    assertTrue(text.contains("2: alpha, beta"));
    assertEquals("all", Banner.scopeLabel(ProjectScope.all()));
    assertEquals("none", Banner.scopeLabel(ProjectScope.of(List.of())));
  }

  @Test
  void fdeKeyTableShowsHandleStateCommentAndFingerprint() {
    var out = new ByteArrayOutputStream();
    var keys =
        List.of(
            new FdeSshKeyStore.SshKeyInfo(
                "SHA256:abc", "id1", "uday", "ssh-ed25519 AAAA", "laptop", Instant.EPOCH, "active"),
            new FdeSshKeyStore.SshKeyInfo(
                "SHA256:xyz", "id2", "mady", "ssh-ed25519 BBBB", null, Instant.EPOCH, "disabled"));

    Banner.printFdeKeyTable(keys, new PrintStream(out, true, StandardCharsets.UTF_8), Ansi.OFF);
    var text = out.toString(StandardCharsets.UTF_8);

    assertTrue(text.contains("HANDLE"));
    assertTrue(text.contains("STATE"));
    assertTrue(text.contains("FINGERPRINT"));
    assertTrue(text.contains("uday"));
    assertTrue(text.contains("disabled"), "a disabled person's key is listed with its state");
    assertTrue(text.contains("laptop"));
    assertTrue(text.contains("SHA256:abc"));
    assertTrue(text.contains("-"), "a missing comment renders as a dash");
  }

  @Test
  void fdePasskeyTableShowsIdLabelAuthenticatorDatesAndSyncState() {
    var out = new ByteArrayOutputStream();
    var credentials =
        List.of(
            new WebauthnCredentialStore.Credential(
                "alpha".getBytes(StandardCharsets.UTF_8),
                "id1",
                new byte[] {1},
                -7,
                0,
                null,
                true,
                true,
                "uday's macbook",
                Instant.parse("2026-07-06T10:15:30Z"),
                Instant.parse("2026-07-07T08:00:00Z")),
            new WebauthnCredentialStore.Credential(
                "bravo".getBytes(StandardCharsets.UTF_8),
                "id1",
                new byte[] {1},
                -7,
                0,
                null,
                false,
                false,
                null,
                Instant.parse("2026-01-02T00:00:00Z"),
                null));

    Banner.printFdePasskeyTable(
        credentials, "uday", new PrintStream(out, true, StandardCharsets.UTF_8), Ansi.OFF);
    var text = out.toString(StandardCharsets.UTF_8);

    assertTrue(text.contains("Passkeys: uday"));
    assertTrue(text.contains("LABEL"));
    assertTrue(text.contains("AUTHENTICATOR"));
    assertTrue(text.contains("SYNCED"));
    assertTrue(text.contains("uday's macbook"));
    assertTrue(text.contains("passkey · 2026-01-02"), "unlabeled rows show the default label");
    assertTrue(text.contains("2026-07-06"));
    assertTrue(text.contains("2026-07-07"));
    assertTrue(text.contains("yes"));
    assertTrue(text.contains("no"));
    assertTrue(text.contains("-"), "a never-used passkey renders last-used as a dash");
  }

  @Test
  void agentSessionsTableShowsStatusAgentSpecAndStarted() {
    var out = new ByteArrayOutputStream();
    var sessions =
        List.<Map<String, Object>>of(
            Map.of("status", "running", "agent", "claude-code", "spec_id", "auth"),
            Map.of("status", "stopped", "agent", "codex", "started_at", "2026-06-16T00:00:00Z"));

    Banner.printAgentSessionsTable(
        sessions, "acme", new PrintStream(out, true, StandardCharsets.UTF_8), Ansi.OFF);
    var text = out.toString(StandardCharsets.UTF_8);

    assertTrue(text.contains("Agent Sessions: acme"));
    assertTrue(text.contains("STATUS"));
    assertTrue(text.contains("running"));
    assertTrue(text.contains("claude-code"));
    assertTrue(text.contains("auth"));
    assertTrue(text.contains("-"), "a missing field renders as a dash");
  }

  @Test
  void bannerShowsCheckForSupported() {
    var output = renderBanner(SUPPORTED);

    assertTrue(output.contains("\u2713"));
    assertFalse(output.contains("\u2717"));
  }

  @Test
  void bannerShowsXForUnsupported() {
    var output = renderBanner(UNSUPPORTED);

    assertTrue(output.contains("\u2717"));
    assertTrue(output.contains("Fedora Linux 41"));
  }

  @Test
  void bannerHasNoAnsiCodesWhenOff() {
    var output = renderBanner(SUPPORTED);

    assertFalse(output.contains("\u001b["), "Should not contain ANSI escape codes");
  }

  @Test
  void stepLineFormatsCorrectly() {
    var line = Banner.stepLine(3, 7, "Installing ZFS utilities...", Ansi.OFF);

    assertTrue(line.contains("[3/7]"));
    assertTrue(line.contains("Installing ZFS utilities..."));
  }

  @Test
  void stepDoneLineHasCheckmark() {
    var line = Banner.stepDoneLine(3, 7, "installed", Ansi.OFF);

    assertTrue(line.contains("[3/7]"));
    assertTrue(line.contains("\u2713"));
    assertTrue(line.contains("installed"));
  }

  @Test
  void errorLineHasXMark() {
    var line = Banner.errorLine("Something failed", Ansi.OFF);

    assertTrue(line.contains("\u2717"));
    assertTrue(line.contains("Something failed"));
  }

  @Test
  void warnLineIsNotAnError() {
    var line = Banner.warnLine("main is behind", Ansi.OFF);

    assertTrue(line.contains("\u26a0"));
    assertTrue(line.contains("main is behind"));
    assertFalse(line.contains("\u2717"));
  }

  @Test
  void unsupportedMessageShowsOsAndSupported() {
    var out = new ByteArrayOutputStream();
    Banner.printUnsupported(UNSUPPORTED, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Unsupported operating system"));
    assertTrue(output.contains("Fedora Linux 41"));
    assertTrue(output.contains("Ubuntu 24.04+"));
  }

  @Test
  void brandingContainsSailAsciiArt() {
    var out = new ByteArrayOutputStream();
    Banner.printBranding(new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("/##\\"), "the pyramid mark leads the wordmark");
    assertTrue(output.contains("███████"), "the SAIL wordmark");
    assertTrue(output.contains("standardapplied/sail"));
  }

  @Test
  void brandingAnimationRequiresInteractiveAnsiOutput() {
    assertTrue(Banner.shouldAnimateBranding(Ansi.AUTO, Map.of(), () -> true));
    assertFalse(Banner.shouldAnimateBranding(Ansi.OFF, Map.of(), () -> true));
    assertFalse(Banner.shouldAnimateBranding(Ansi.AUTO, Map.of(), () -> false));
  }

  @Test
  void brandingAnimationHonorsEnvironmentOptOuts() {
    assertFalse(
        Banner.shouldAnimateBranding(Ansi.AUTO, Map.of("SAIL_NO_ANIMATION", "1"), () -> true));
    assertFalse(Banner.shouldAnimateBranding(Ansi.AUTO, Map.of("CI", "true"), () -> true));
    assertFalse(Banner.shouldAnimateBranding(Ansi.AUTO, Map.of("NO_COLOR", "1"), () -> true));
    assertFalse(Banner.shouldAnimateBranding(Ansi.AUTO, Map.of("TERM", "dumb"), () -> true));
  }

  @Test
  void bannerBordersAlign() {
    var output = renderBanner(SUPPORTED);
    var lines = output.split("\n");

    for (var line : lines) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
  }

  @Test
  void bannerWithNullHostname() {
    var info = new HostDetector.HostInfo(null, "ubuntu", "24.04", null, 4, 4, 8192, true);
    var output = renderBanner(info);

    assertTrue(output.contains("Host Detection"));
    assertTrue(output.contains("4 cores"));
    assertTrue(output.contains("8,192 MB"));
  }

  @Test
  void bannerUnsupportedBordersAlign() {
    var output = renderBanner(UNSUPPORTED);
    var lines = output.split("\n");

    for (var line : lines) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
  }

  @Test
  void bannerWithLongHostname() {
    var info =
        new HostDetector.HostInfo(
            "very-long-hostname-that-might-push-limits",
            "ubuntu",
            "24.04",
            "Ubuntu 24.04.1 LTS",
            32,
            64,
            131072,
            true);
    var output = renderBanner(info);

    var lines = output.split("\n");
    for (var line : lines) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
  }

  @Test
  void bannerWithVeryLongOsNameTriggersMinPadding() {
    var info =
        new HostDetector.HostInfo(
            "host",
            "ubuntu",
            "24.04",
            "Ubuntu 24.04.1 LTS with a very long name that exceeds the box width entirely",
            4,
            4,
            8192,
            true);
    var output = renderBanner(info);

    assertTrue(output.contains("Host Detection"));
    assertTrue(output.contains("Ubuntu 24.04.1 LTS with a very long name"));
  }

  @Test
  void prerequisitesAllPresentShowsCheckmarks() {
    var result =
        new PrerequisiteChecker.CheckResult(
            List.of(
                new PrerequisiteChecker.Prerequisite("bash", null, "Shell execution"),
                new PrerequisiteChecker.Prerequisite("curl", "curl", "Downloading signing keys")),
            List.of());
    var out = new ByteArrayOutputStream();
    Banner.printPrerequisites(result, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Checking prerequisites"));
    assertTrue(output.contains("\u2713"));
    assertTrue(output.contains("bash"));
    assertTrue(output.contains("curl"));
    assertFalse(output.contains("\u2717"));
  }

  @Test
  void prerequisitesMissingShowsXMarks() {
    var result =
        new PrerequisiteChecker.CheckResult(
            List.of(new PrerequisiteChecker.Prerequisite("bash", null, "Shell execution")),
            List.of(
                new PrerequisiteChecker.Prerequisite("curl", "curl", "Downloading signing keys")));
    var out = new ByteArrayOutputStream();
    Banner.printPrerequisites(result, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("\u2713"));
    assertTrue(output.contains("\u2717"));
  }

  @Test
  void missingPrerequisitesSummaryShowsInstallCommand() {
    var missing =
        List.of(
            new PrerequisiteChecker.Prerequisite("curl", "curl", "Downloading signing keys"),
            new PrerequisiteChecker.Prerequisite("gpg", "gnupg", "Verifying signing keys"));
    var out = new ByteArrayOutputStream();
    Banner.printMissingPrerequisites(missing, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Missing commands:"));
    assertTrue(output.contains("curl, gpg"));
    assertTrue(output.contains("apt-get install -y curl gnupg"));
  }

  @Test
  void missingPrerequisitesWithoutPackageSkipsInstallLine() {
    var missing = List.of(new PrerequisiteChecker.Prerequisite("bash", null, "Shell execution"));
    var out = new ByteArrayOutputStream();
    Banner.printMissingPrerequisites(missing, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Missing commands:"));
    assertTrue(output.contains("bash"));
    assertFalse(output.contains("apt-get install"));
  }

  @Test
  void stepSkippedLineHasArrow() {
    var line = Banner.stepSkippedLine(2, 7, "already done", Ansi.OFF);

    assertTrue(line.contains("[2/7]"));
    assertTrue(line.contains("\u2192"));
    assertTrue(line.contains("already done"));
  }

  @Test
  void projectSummaryShowsAllFields() {
    var config =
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
    var out = new ByteArrayOutputStream();
    Banner.printProjectSummary(config, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Project"));
    assertTrue(output.contains("acme-health"));
    assertTrue(output.contains("ubuntu/24.04"));
    assertTrue(output.contains("4 cores"));
    assertTrue(output.contains("12GB"));
    assertTrue(output.contains("150GB"));
    assertTrue(output.contains("1 user + 5 baseline"));
    assertTrue(output.contains("dev"));
  }

  @Test
  void projectSummaryBordersAlign() {
    var config =
        new ProjectDefinition(
            "test-proj",
            null,
            new ProjectDefinition.Resources(2, "4GB", "50GB"),
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null);
    var out = new ByteArrayOutputStream();
    Banner.printProjectSummary(config, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);
    var lines = output.split("\n");

    for (var line : lines) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
  }

  private static String created(OperatorCommand operator) {
    var out = new ByteArrayOutputStream();
    Banner.printProjectCreated("acme-health", operator, new PrintStream(out), Ansi.OFF);
    return out.toString(StandardCharsets.UTF_8);
  }

  @Test
  void aCreatedProjectNamesItsConnectAndShellCommandsAsTheOperatorTypesThem() {
    assertEquals(
        """
          \u2713 Project acme-health created.
            \u2192 Connect: sudo sail project connect acme-health
            \u2192 Shell:   sudo sail project shell acme-health
        """,
        created(OperatorCommand.SUDO));
    assertEquals(
        """
          \u2713 Project acme-health created.
            \u2192 Connect: sail project connect acme-health
            \u2192 Shell:   sail project shell acme-health
        """,
        created(OperatorCommand.PLAIN));
  }

  @Test
  void theSshConfigJumpsThroughTheBoxByItsHostname() {
    var out = new ByteArrayOutputStream();

    Banner.printSshConfig(
        "acme",
        "mainbox",
        "34.1.2.3",
        "dev",
        "10.1.1.5",
        "~/.ssh/id_ed25519",
        OperatorCommand.SUDO,
        new PrintStream(out),
        Ansi.OFF);

    assertEquals(
        """

            # Add to ~/.ssh/config on your Mac:

            Host mainbox
                HostName 34.1.2.3
                User dev
                IdentityFile ~/.ssh/id_ed25519

            Host acme
                HostName 10.1.1.5
                User dev
                ProxyJump mainbox
                IdentityFile ~/.ssh/id_ed25519

            \u2192 SSH:     ssh acme
            \u2192 Shell:   sudo sail project shell acme
        """,
        out.toString(StandardCharsets.UTF_8));
  }

  @Test
  void aProjectNamedLikeTheBoxIsReachedByItsOwnAliasAndShelledIntoByItsName() {
    var out = new ByteArrayOutputStream();

    Banner.printSshConfig(
        "gamma",
        "gamma",
        "192.0.2.1",
        "dev",
        "10.0.0.2",
        "~/.ssh/id_ed25519",
        OperatorCommand.PLAIN,
        new PrintStream(out),
        Ansi.OFF);

    assertEquals(
        """

            # Add to ~/.ssh/config on your Mac:

            Host gamma
                HostName 192.0.2.1
                User dev
                IdentityFile ~/.ssh/id_ed25519

            Host gamma.project
                HostName 10.0.0.2
                User dev
                ProxyJump gamma
                IdentityFile ~/.ssh/id_ed25519

            \u2192 SSH:     ssh gamma.project
            \u2192 Shell:   sail project shell gamma
        """,
        out.toString(StandardCharsets.UTF_8));
  }

  @Test
  void resumeInfoShowsCompletedPhaseAndError() {
    var state =
        new ProvisionState(
            "PACKAGES_INSTALLED",
            "2026-02-18T10:30:00Z",
            "2026-02-18T10:34:22Z",
            new ProvisionState.ProvisionError(
                "SSH_CONFIGURED", "Failed to create user", "2026-02-18T10:34:22Z"),
            "inputs-x");
    var out = new ByteArrayOutputStream();
    Banner.printResumeInfo(state, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Resuming incomplete provisioning"));
    assertTrue(output.contains("PACKAGES_INSTALLED"));
    assertTrue(output.contains("SSH_CONFIGURED"));
    assertTrue(output.contains("Failed to create user"));
  }

  @Test
  void resumeInfoWithoutErrorShowsOnlyPhase() {
    var state = new ProvisionState("NETWORK_READY", "2026-02-18T10:30:00Z", null, null, "inputs-x");
    var out = new ByteArrayOutputStream();
    Banner.printResumeInfo(state, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("NETWORK_READY"));
    assertFalse(output.contains("Prior failure"));
  }

  @Test
  void snapshotTableShowsLabelAndTimestamp() {
    var snapshots =
        List.of(
            new SnapshotManager.SnapshotInfo(
                "snap-20260219-100000", "2026-02-19T10:00:00.123456789Z"),
            new SnapshotManager.SnapshotInfo("pre-agent", "2026-02-19T14:30:22.987654321Z"));
    var out = new ByteArrayOutputStream();
    Banner.printSnapshotTable("acme-health", snapshots, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Snapshots: acme-health"));
    assertTrue(output.contains("snap-20260219-100000"));
    assertTrue(output.contains("pre-agent"));
    assertTrue(output.contains("2026-02-19 10:00:00"));
    assertTrue(output.contains("2026-02-19 14:30:22"));
  }

  @Test
  void snapshotTableBordersAlign() {
    var snapshots =
        List.of(
            new SnapshotManager.SnapshotInfo("snap-20260219-100000", "2026-02-19T10:00:00Z"),
            new SnapshotManager.SnapshotInfo("short", "2026-01-01T00:00:00Z"));
    var out = new ByteArrayOutputStream();
    Banner.printSnapshotTable("test", snapshots, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    for (var line : output.split("\n")) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
  }

  @Test
  void snapshotCreatedShowsCheckmarkAndLabel() {
    var out = new ByteArrayOutputStream();
    Banner.printSnapshotCreated(
        "acme-health", "snap-20260219-100000", new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("\u2713"));
    assertTrue(output.contains("Snapshot created"));
    assertTrue(output.contains("snap-20260219-100000"));
  }

  @Test
  void snapshotRestoredShowsContainerAndLabel() {
    var out = new ByteArrayOutputStream();
    Banner.printSnapshotRestored("acme-health", "pre-agent", new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("\u2713"));
    assertTrue(output.contains("Restored"));
    assertTrue(output.contains("acme-health"));
    assertTrue(output.contains("pre-agent"));
  }

  @Test
  void snapshotTableHandlesNullTimestamp() {
    var snapshots = List.of(new SnapshotManager.SnapshotInfo("test-snap", null));
    var out = new ByteArrayOutputStream();
    Banner.printSnapshotTable("proj", snapshots, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("test-snap"));
    assertTrue(output.contains("-")); // null timestamp → "-"
  }

  @Test
  void snapshotTableWithLongContainerName() {
    var snapshots = List.of(new SnapshotManager.SnapshotInfo("snap-1", "2026-02-19T10:00:00Z"));
    var out = new ByteArrayOutputStream();
    Banner.printSnapshotTable(
        "very-long-project-name-that-might-push-limits", snapshots, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("very-long-project-name"));
    assertTrue(output.contains("snap-1"));
  }

  private static final HostYaml SAMPLE_HOST_YAML =
      new HostYaml(
          "zfs",
          "devpool",
          "/dev/sdb",
          "incusbr0",
          "singlr-base",
          "ubuntu/24.04",
          "6.21",
          null,
          "2026-02-18T01:00:00Z");

  @Test
  void aBoxSpansTheTerminalStdoutReachesOrAHundredColumnsIntoAPipeOrAFile() {
    assertEquals(80, Banner.columns(true, () -> 80));
    assertEquals(12, Banner.columns(true, () -> 12));
    assertEquals(Banner.DEFAULT_COLUMNS, Banner.columns(true, () -> 0));
    assertEquals(Banner.DEFAULT_COLUMNS, Banner.columns(false, () -> 80));
  }

  @Test
  void aTableGivesWayToTheTerminalByCuttingItsWidestColumn() {
    var session =
        Map.<String, Object>of(
            "status", "running",
            "agent", "claude-code",
            "spec_id", "s".repeat(80),
            "started_at", "2026-10-25T00:00:00Z");

    for (var columns : List.of(Banner.DEFAULT_COLUMNS, 60, 32, 12, 7, 3, 1)) {
      var lines =
          printedAt(
              columns,
              out -> Banner.printAgentSessionsTable(List.of(session), "acme", out, Ansi.OFF));

      assertEquals(List.of(columns), widths(lines), String.join("\n", lines));
    }
    var lines =
        printedAt(
            Banner.DEFAULT_COLUMNS,
            out -> Banner.printAgentSessionsTable(List.of(session), "acme", out, Ansi.OFF));
    assertEquals(
        List.of("  │  running  claude-code  " + "s".repeat(48) + "…  2026-10-25T00:00:00Z │"),
        lines.stream().filter(line -> line.contains("running")).toList());
  }

  @Test
  void aTitleLongerThanItsBoxIsCutInsideTheBorder() {
    var config =
        new ProjectDefinition(
            "p".repeat(63), null, null, null, null, null, null, null, null, null, null);

    var lines =
        printedAt(
            60,
            out ->
                Banner.printProjectConfig(config, new ContainerState.NotCreated(), out, Ansi.OFF));

    assertEquals(List.of(60), widths(lines), String.join("\n", lines));
    assertEquals("  ╭─ Project: " + "p".repeat(43) + "…─╮", lines.getFirst());
  }

  @Test
  void aWideCharacterTakesTwoOfTheColumnsARowFits() {
    var config =
        new ProjectDefinition(
            "acme", "界".repeat(100), null, null, null, null, null, null, null, null, null);

    var lines =
        printedAt(
            Banner.DEFAULT_COLUMNS,
            out ->
                Banner.printProjectConfig(config, new ContainerState.NotCreated(), out, Ansi.OFF));

    assertEquals(List.of(Banner.DEFAULT_COLUMNS), widths(lines), String.join("\n", lines));
    assertEquals(
        List.of("  │  Description: " + "界".repeat(40) + "…│"),
        lines.stream().filter(line -> line.contains("Description:")).toList());
  }

  @Test
  void anEmojiTakesTwoOfTheColumnsARowFits() {
    var config =
        new ProjectDefinition(
            "acme",
            "\uD83D\uDE80".repeat(100),
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null);

    var lines =
        printedAt(
            Banner.DEFAULT_COLUMNS,
            out ->
                Banner.printProjectConfig(config, new ContainerState.NotCreated(), out, Ansi.OFF));

    assertEquals(List.of(Banner.DEFAULT_COLUMNS), widths(lines), String.join("\n", lines));
    assertEquals(
        List.of("  │  Description: " + "\uD83D\uDE80".repeat(40) + "…│"),
        lines.stream().filter(line -> line.contains("Description:")).toList());
  }

  @Test
  void anEmojiPresentedByASelectorTakesTwoOfTheColumnsARowFits() {
    var config =
        new ProjectDefinition(
            "acme",
            "\u263A\uFE0F".repeat(100),
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null);

    var lines =
        printedAt(
            Banner.DEFAULT_COLUMNS,
            out ->
                Banner.printProjectConfig(config, new ContainerState.NotCreated(), out, Ansi.OFF));

    assertEquals(List.of(Banner.DEFAULT_COLUMNS), widths(lines), String.join("\n", lines));
    assertEquals(
        List.of("  │  Description: " + "\u263A\uFE0F".repeat(40) + "…│"),
        lines.stream().filter(line -> line.contains("Description:")).toList());
  }

  @Test
  void aTabOrLineBreakInAValueIsASpaceTheRowFits() {
    var config =
        new ProjectDefinition(
            "acme", "a\tb\nc\r".repeat(30), null, null, null, null, null, null, null, null, null);

    var lines =
        printedAt(
            Banner.DEFAULT_COLUMNS,
            out ->
                Banner.printProjectConfig(config, new ContainerState.NotCreated(), out, Ansi.OFF));

    assertEquals(List.of(Banner.DEFAULT_COLUMNS), widths(lines), String.join("\n", lines));
    assertEquals(
        List.of("  │  Description: " + "a b c ".repeat(13) + "a …│"),
        lines.stream().filter(line -> line.contains("Description:")).toList());
  }

  @Test
  void aCursorMoveInAValueIsTextTheRowFits() {
    var config =
        new ProjectDefinition(
            "acme", "\033[99CXX", null, null, null, null, null, null, null, null, null);

    var lines =
        printedAt(
            Banner.DEFAULT_COLUMNS,
            out ->
                Banner.printProjectConfig(config, new ContainerState.NotCreated(), out, Ansi.OFF));

    assertEquals(List.of(), lines.stream().filter(line -> line.contains("\033")).toList());
    assertEquals(1, widths(lines).size(), String.join("\n", lines));
    assertEquals(
        List.of("  │  Description:  [99CXX"),
        lines.stream()
            .filter(line -> line.contains("Description:"))
            .map(line -> line.replaceAll(" *│$", ""))
            .toList());
  }

  @Test
  void theBrandingAboveAStatusBoxFitsTheTerminalToo() {
    var lines =
        printedAt(
            32,
            out -> {
              Banner.printBranding(out, Ansi.OFF);
              Banner.printHostStatus(
                  SAMPLE_HOST_YAML,
                  "6.22",
                  null,
                  SUPPORTED,
                  List.of(),
                  false,
                  "unavailable (incus list failed)",
                  out,
                  Ansi.OFF);
            });

    assertEquals(List.of(32), widths(lines), String.join("\n", lines));
    assertTrue(lines.contains("  Isolated dev environments for…"), String.join("\n", lines));
    assertTrue(lines.contains("  https://github.com/standardap…"), String.join("\n", lines));
  }

  @Test
  void aColoredBoxInATerminalNarrowerThanItsBordersIsCutAndReset() {
    var lines =
        printedAt(3, out -> Banner.printHostDetection(SUPPORTED, out, Ansi.ON)).stream()
            .filter(line -> !line.isBlank())
            .toList();

    assertEquals(List.of(3), widths(lines), String.join("\n", lines));
    assertTrue(
        lines.stream().allMatch(line -> line.endsWith("…\033[0m")), String.join("\n", lines));
  }

  @Test
  void aLaunchLineLongerThanTheTerminalIsPrintedWholeSoItsBranchAndCommandsCopy() {
    var branch = "agent/" + "b".repeat(100);
    var project = "p".repeat(60);

    var lines =
        printedAt(
            32,
            out ->
                Banner.printAgentLaunched(
                    project, null, branch, OperatorCommand.SUDO, out, Ansi.ON));

    assertEquals(
        List.of(
            "  ✓ Agent launched in background",
            "    Branch:  " + branch,
            "    Log:     sudo sail agent log " + project + " --follow",
            "    Stop:    sudo sail agent stop " + project),
        lines.stream().map(line -> line.replaceAll("\033\\[[0-9;]*m", "")).toList());
  }

  @Test
  void aLineOutsideABoxPrintsAControlInAValueAsASpace() {
    var lines =
        printedAt(
            100,
            out ->
                Banner.printAgentLaunched(
                    "acme", "fix\033[2Jthe\tbuild", null, OperatorCommand.SUDO, out, Ansi.OFF));

    assertEquals(
        List.of("    Task:    fix [2Jthe build"),
        lines.stream().filter(line -> line.contains("Task:")).toList());
  }

  @Test
  void aBoxInATerminalNarrowerThanItsRowsSpansTheTerminalExactly() {
    for (var columns : List.of(32, 16, 8, 7, 3, 1)) {
      var detection =
          printedAt(columns, out -> Banner.printHostDetection(SUPPORTED, out, Ansi.OFF));
      var status =
          printedAt(
              columns,
              out ->
                  Banner.printHostStatus(
                      SAMPLE_HOST_YAML,
                      "6.22",
                      "sudo sail host incus upgrade",
                      SUPPORTED,
                      List.of(),
                      false,
                      "unavailable (incus list failed)",
                      out,
                      Ansi.OFF));

      assertEquals(List.of(columns), widths(detection), String.join("\n", detection));
      assertEquals(List.of(columns), widths(status), String.join("\n", status));
    }
    assertEquals(
        List.of("  │  OS:          U… ✓   │"),
        printedAt(26, out -> Banner.printHostDetection(SUPPORTED, out, Ansi.OFF)).stream()
            .filter(line -> line.contains("OS:"))
            .toList());
  }

  private static List<String> printedAt(int columns, Consumer<PrintStream> print) {
    var out = new ByteArrayOutputStream();
    ScopedValue.where(Banner.COLUMNS, columns)
        .run(() -> print.accept(new PrintStream(out, true, StandardCharsets.UTF_8)));
    return out.toString(StandardCharsets.UTF_8).lines().filter(l -> !l.isEmpty()).toList();
  }

  /**
   * The columns each line spans, measured apart from {@link Strings#columns}: escapes dropped, and
   * the only wide characters these tests print, 界 and 🚀, counted twice, and a tab taken to the
   * next of a terminal's eight-column tab stops.
   */
  private static List<Integer> widths(List<String> lines) {
    return lines.stream()
        .map(line -> line.replaceAll("\033\\[[0-9;]*m", ""))
        .map(BannerTest::spanned)
        .distinct()
        .toList();
  }

  private static int spanned(String line) {
    return line.codePoints()
        .reduce(
            0,
            (at, c) ->
                c == '\t'
                    ? at / 8 * 8 + 8
                    : at
                        + (c == '界' || c == 0x1F680 || c == 0xFE0F ? 2 : 1)
                        - (c == 0xFE0F ? 1 : 0));
  }

  @Test
  void aValueTooLongForARowWithAnIndicatorIsCutBeforeTheIndicator() {
    var out = new ByteArrayOutputStream();
    Banner.printHostDetection(
        new HostDetector.HostInfo(
            "main", "ubuntu", "24.04", "Ubuntu " + "x".repeat(200), 4, 8, 16384, true),
        new PrintStream(out),
        Ansi.OFF);

    var lines = out.toString(StandardCharsets.UTF_8).lines().filter(l -> !l.isEmpty()).toList();
    assertEquals(
        List.of(Banner.DEFAULT_COLUMNS),
        lines.stream().map(String::length).distinct().toList(),
        String.join("\n", lines));
    assertEquals(
        List.of("  │  OS:          Ubuntu " + "x".repeat(68) + "… ✓   │"),
        lines.stream().filter(line -> line.contains("OS:")).toList());
  }

  @Test
  void hostStatusShowsAllFields() {
    var out = new ByteArrayOutputStream();
    Banner.printHostStatus(
        SAMPLE_HOST_YAML,
        "6.22",
        null,
        SUPPORTED,
        List.of("devpool (zfs, /dev/sdb): 810.0 GiB free of 960.0 GiB"),
        false,
        "2 total (1 running, 1 stopped)",
        new PrintStream(out),
        Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Host Status"));
    assertTrue(output.contains("singular-main"));
    assertTrue(output.contains("Ubuntu 24.04.1 LTS"));
    assertTrue(output.contains("6 cores / 12 threads"));
    assertTrue(output.contains("31,868 MB"));
    assertTrue(
        output.contains("│  Pool:        devpool (zfs, /dev/sdb): 810.0 GiB free of 960.0 GiB"),
        output);
    assertTrue(output.contains("│  Incus:       6.22 "), output);
    assertFalse(output.contains("6.21"), "the version running now, not the one init recorded");
    assertTrue(output.contains("2026-02-18 01:00:00"));
    assertTrue(output.contains("2 total (1 running, 1 stopped)"));
    assertFalse(output.contains("Note:"), "a zfs pool's limits are enforced");
  }

  @Test
  void hostStatusBordersAlign() {
    var out = new ByteArrayOutputStream();
    Banner.printHostStatus(
        SAMPLE_HOST_YAML,
        "6.21",
        null,
        SUPPORTED,
        List.of("devpool (dir, /var/lib/incus/storage-pools/devpool): 1.0 GiB free of 9.0 GiB"),
        true,
        "0 total (0 running, 0 stopped)",
        new PrintStream(out),
        Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    for (var line : output.split("\n")) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
  }

  @Test
  void hostStatusNamesEveryPoolAndSaysADirPoolsLimitsAreAdvisory() {
    var out = new ByteArrayOutputStream();
    Banner.printHostStatus(
        SAMPLE_HOST_YAML,
        "6.21",
        null,
        SUPPORTED,
        List.of(
            "devpool (dir, /var/lib/incus/storage-pools/devpool): 774.0 GiB free of 894.0 GiB",
            "tank (zfs, /var/lib/incus/disks/tank.img): free space unknown"),
        true,
        "0 total (0 running, 0 stopped)",
        new PrintStream(out),
        Ansi.OFF);

    assertEquals(
        List.of(
            "  │  Pool:        devpool (dir, /var/lib/incus/storage-pools/devpool): 774.0 GiB free"
                + " of 894.0 GiB",
            "  │  Pool:        tank (zfs, /var/lib/incus/disks/tank.img): free space unknown",
            "  │  Note:        Disk limits on a dir pool are advisory"),
        out.toString(StandardCharsets.UTF_8)
            .lines()
            .filter(line -> line.contains("Pool:") || line.contains("Note:"))
            .map(line -> line.replaceAll(" *│$", ""))
            .toList());
  }

  @Test
  void podmanTableShowsServices() {
    var svc1 = new LinkedHashMap<String, Object>();
    svc1.put("Names", List.of("postgres"));
    svc1.put("Image", "postgres:16");
    svc1.put("Status", "Up 3 hours");
    var svc2 = new LinkedHashMap<String, Object>();
    svc2.put("Names", List.of("meilisearch"));
    svc2.put("Image", "getmeili/meilisearch:latest");
    svc2.put("Status", "Up 3 hours");
    var out = new ByteArrayOutputStream();
    Banner.printPodmanTable("acme", List.of(svc1, svc2), new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Services: acme"));
    assertTrue(output.contains("postgres"));
    assertTrue(output.contains("postgres:16"));
    assertTrue(output.contains("meilisearch"));
    assertTrue(output.contains("Up 3 hours"));
  }

  @Test
  void podmanTableTruncatesLongImageNames() {
    var svc = new LinkedHashMap<String, Object>();
    svc.put("Names", List.of("redpanda"));
    svc.put("Image", "redpandadata/redpanda:latest");
    svc.put("Status", "Up 1 hour");
    var out = new ByteArrayOutputStream();
    Banner.printPodmanTable("proj", List.of(svc), new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("..."));
    assertTrue(output.contains("redpanda"));
  }

  @Test
  void podmanTableBordersAlign() {
    var svc = new LinkedHashMap<String, Object>();
    svc.put("Names", List.of("postgres"));
    svc.put("Image", "postgres:16");
    svc.put("Status", "Up 3 hours");
    var out = new ByteArrayOutputStream();
    Banner.printPodmanTable("test", List.of(svc), new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    for (var line : output.split("\n")) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
  }

  @Test
  void podmanTableHandlesNameAsString() {
    var svc = new LinkedHashMap<String, Object>();
    svc.put("Name", "postgres");
    svc.put("Image", "postgres:16");
    svc.put("State", "running");
    var out = new ByteArrayOutputStream();
    Banner.printPodmanTable("proj", List.of(svc), new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("postgres"));
  }

  @Test
  void sshTunnelsPrintsSinglePort() {
    var out = new ByteArrayOutputStream();
    Banner.printSshTunnels("acme", null, List.of(5432), new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("-L 5432:localhost:5432"));
    assertTrue(output.contains("dev@acme"));
    assertTrue(output.contains("-N"));
  }

  @Test
  void sshTunnelsPrintsMultiplePortsSorted() {
    var out = new ByteArrayOutputStream();
    Banner.printSshTunnels("proj", null, List.of(6379, 5432, 9092), new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("-L 5432:localhost:5432"));
    assertTrue(output.contains("-L 6379:localhost:6379"));
    assertTrue(output.contains("-L 9092:localhost:9092"));
    assertTrue(output.contains("dev@proj"));
    var idx5432 = output.indexOf("5432");
    var idx6379 = output.indexOf("6379");
    var idx9092 = output.indexOf("9092");
    assertTrue(idx5432 < idx6379);
    assertTrue(idx6379 < idx9092);
  }

  @Test
  void sshTunnelsEmptyPortsPrintsNothing() {
    var out = new ByteArrayOutputStream();
    Banner.printSshTunnels("proj", null, List.of(), new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.isEmpty());
  }

  @Test
  void sshTunnelsNullPortsPrintsNothing() {
    var out = new ByteArrayOutputStream();
    Banner.printSshTunnels("proj", null, null, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.isEmpty());
  }

  @Test
  void theAgentAuthTunnelForwardsTheGivenPortAtBothEnds() {
    var out = new ByteArrayOutputStream();
    Banner.printAgentAuthTunnel("acme", 4100, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(
        output.endsWith("ssh -N -L 4100:localhost:4100 acme" + System.lineSeparator()), output);
    assertTrue(output.contains("Agent auth"));
  }

  @Test
  void aProjectNamedLikeTheBoxIsTunnelledToByItsOwnAlias() {
    var box = HostInfo.hostname();
    var ports = new ByteArrayOutputStream();
    var agentAuth = new ByteArrayOutputStream();

    Banner.printSshTunnels(box, null, List.of(5432), new PrintStream(ports), Ansi.OFF);
    Banner.printAgentAuthTunnel(box, 4100, new PrintStream(agentAuth), Ansi.OFF);

    assertEquals(
        "    \u2192 Ports:   ssh -L 5432:localhost:5432 dev@" + box + ".project -N\n",
        ports.toString(StandardCharsets.UTF_8));
    assertEquals(
        "    \u2192 Agent auth: ssh -N -L 4100:localhost:4100 " + box + ".project\n",
        agentAuth.toString(StandardCharsets.UTF_8));
  }

  @Test
  void projectConfigShowsAllFields() {
    var services = new LinkedHashMap<String, ProjectDefinition.Service>();
    services.put(
        "postgres", new ProjectDefinition.Service("postgres:16", List.of(5432), null, null, null));
    services.put(
        "meilisearch",
        new ProjectDefinition.Service(
            "getmeili/meilisearch:latest", List.of(7700), null, null, null));
    var runtimes = new LinkedHashMap<String, ProjectDefinition.Runtime>();
    runtimes.put("jdk", ProjectDefinition.Runtime.script("25", "install-jdk", "java -version"));
    runtimes.put("ripgrep", ProjectDefinition.Runtime.apt("ripgrep"));
    runtimes.put("tool", ProjectDefinition.Runtime.script(null, "install-tool", null));
    var config =
        new ProjectDefinition(
            "acme-health",
            "Acme Health Platform",
            new ProjectDefinition.Resources(4, "12GB", "150GB"),
            "ubuntu/24.04",
            List.of("postgresql-client-16"),
            new ProjectDefinition.Runtimes(runtimes),
            null,
            services,
            null,
            new ProjectDefinition.Agent("claude-code", true, "sail/", null, null, null, null),
            null);
    var state = new ContainerState.Running("10.0.0.42");
    var out = new ByteArrayOutputStream();
    Banner.printProjectConfig(config, state, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("acme-health"));
    assertTrue(output.contains("Acme Health Platform"));
    assertTrue(output.contains("4 cores"));
    assertTrue(output.contains("12GB"));
    assertTrue(output.contains("150GB"));
    assertTrue(output.contains("Running"));
    assertTrue(output.contains("10.0.0.42"));
    assertTrue(output.contains("jdk:         25"), output);
    assertTrue(output.contains("ripgrep:     apt"), output);
    assertTrue(output.contains("tool:        script"), output);
    assertTrue(output.contains("postgres (5432)"));
    assertTrue(output.contains("meilisearch (7700)"));
    assertTrue(output.contains("claude-code"));
    assertTrue(output.contains("dev"));
  }

  @Test
  void projectConfigWithStoppedContainer() {
    var config =
        new ProjectDefinition(
            "test",
            null,
            new ProjectDefinition.Resources(2, "4GB", "50GB"),
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null);
    var state = new ContainerState.Stopped();
    var out = new ByteArrayOutputStream();
    Banner.printProjectConfig(config, state, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Stopped"));
  }

  @Test
  void aFrozenContainerReadsAsFrozenInEveryView() {
    var frozen = new ContainerState.Frozen();
    var line = new ByteArrayOutputStream();
    Banner.printContainerStatus("acme", frozen, new PrintStream(line), Ansi.OFF);
    var table = new ByteArrayOutputStream();
    Banner.printProjectTable(
        List.of(new ContainerManager.ContainerInfo("acme", frozen, null)),
        new PrintStream(table),
        Ansi.OFF);
    var config = new ByteArrayOutputStream();
    Banner.printProjectConfig(
        new ProjectDefinition(
            "acme",
            null,
            new ProjectDefinition.Resources(2, "4GB", "50GB"),
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null),
        frozen,
        new PrintStream(config),
        Ansi.OFF);

    assertEquals("  \u25a0 acme is frozen\n", line.toString(StandardCharsets.UTF_8));
    assertTrue(table.toString(StandardCharsets.UTF_8).contains(" Frozen "), table.toString());
    assertTrue(config.toString(StandardCharsets.UTF_8).contains(" Frozen "), config.toString());
    assertFalse(
        (table.toString(StandardCharsets.UTF_8) + config.toString(StandardCharsets.UTF_8))
            .contains("Error"));
  }

  @Test
  void projectConfigMinimalConfig() {
    var config =
        new ProjectDefinition(
            "minimal",
            null,
            new ProjectDefinition.Resources(2, "4GB", "50GB"),
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null);
    var state = new ContainerState.NotCreated();
    var out = new ByteArrayOutputStream();
    Banner.printProjectConfig(config, state, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("minimal"));
    assertTrue(output.contains("Not created"));
    assertFalse(output.contains("JDK:"));
    assertFalse(output.contains("Agent:"));
    assertTrue(output.contains("SSH user:    dev"));
  }

  @Test
  void projectConfigBordersAlign() {
    var config =
        new ProjectDefinition(
            "acme",
            "Desc",
            new ProjectDefinition.Resources(2, "4GB", "50GB"),
            "ubuntu/24.04",
            null,
            new ProjectDefinition.Runtimes(
                Map.of(
                    "bun", ProjectDefinition.Runtime.script("1.3.3", "install", "bun --version"))),
            null,
            null,
            null,
            new ProjectDefinition.Agent("claude-code", false, null, null, null, null, null),
            null);
    var state = new ContainerState.Running("10.0.0.1");
    var out = new ByteArrayOutputStream();
    Banner.printProjectConfig(config, state, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    for (var line : output.split("\n")) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
  }

  @Test
  void everyProjectSummarizesItsSshUserAsDev() {
    var config =
        new ProjectDefinition(
            "acme",
            null,
            new ProjectDefinition.Resources(2, "4GB", "50GB"),
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            null);
    var summary = new ByteArrayOutputStream();
    var projectConfig = new ByteArrayOutputStream();

    Banner.printProjectSummary(config, new PrintStream(summary), Ansi.OFF);
    Banner.printProjectConfig(
        config, new ContainerState.NotCreated(), new PrintStream(projectConfig), Ansi.OFF);

    assertTrue(summary.toString(StandardCharsets.UTF_8).contains("SSH user:    dev"));
    assertTrue(projectConfig.toString(StandardCharsets.UTF_8).contains("SSH user:    dev"));
  }

  @Test
  void everyCommandABannerNamesIsWordedForTheOperator() {
    for (var operator : List.of(OperatorCommand.PLAIN, OperatorCommand.SUDO)) {
      var sail = operator.sail("");
      var overcommit = new ByteArrayOutputStream();
      Banner.printOvercommitWarning(
          new ResourceChecker.OvercommitStatus(12, 6, 49152, 32768),
          operator,
          new PrintStream(overcommit),
          Ansi.OFF);
      var status = new ByteArrayOutputStream();
      Banner.printAgentStatus(
          "gamma",
          "",
          new AgentSession.SessionInfo(true, 42, "auth", "2026-03-02T01:00:00Z", "sail/x", "/l"),
          0,
          0,
          Map.of(),
          operator,
          new PrintStream(status),
          Ansi.OFF);
      var report = new ByteArrayOutputStream();
      Banner.printAgentReport(
          "gamma",
          "",
          new AgentReporter.Report(
              "gamma",
              "Completed",
              "2026-03-02T01:00:00Z",
              "2026-03-02T04:42:00Z",
              "3h 42m",
              "sail/x",
              List.of(
                  new Spec(
                      "docs",
                      "gamma",
                      "Update docs",
                      SpecStatus.PENDING,
                      null,
                      List.of(),
                      List.of(),
                      null,
                      null,
                      null,
                      null)),
              1,
              5,
              false,
              null,
              null,
              false,
              null,
              0),
          operator,
          new PrintStream(report),
          Ansi.OFF);

      assertEquals(
          List.of(
              "    Use '" + sail + "project stop <project>' to stop projects and free resources.",
              "    Tail output: " + sail + "agent log gamma --follow",
              "    " + sail + "agent log gamma --tail 50    # see agent output",
              "    " + sail + "spec dispatch --project gamma   # continue 1 remaining specs"),
          commandLines(overcommit, status, report),
          operator.toString());
    }
  }

  private static List<String> commandLines(ByteArrayOutputStream... outputs) {
    return List.of(outputs).stream()
        .flatMap(output -> output.toString(StandardCharsets.UTF_8).lines())
        .filter(line -> line.contains("sail "))
        .toList();
  }

  @Test
  void overcommitWarningShowsCpuAndMemory() {
    var status = new ResourceChecker.OvercommitStatus(12, 6, 49152, 32768);
    var out = new ByteArrayOutputStream();
    Banner.printOvercommitWarning(status, OperatorCommand.PLAIN, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Overcommit warning"));
    assertTrue(output.contains("CPU 12/6 threads"));
    assertTrue(output.contains("Memory 48GB/32GB"));
    assertTrue(output.contains("sail project stop"));
  }

  @Test
  void overcommitWarningCpuOnly() {
    var status = new ResourceChecker.OvercommitStatus(12, 6, 16384, 32768);
    var out = new ByteArrayOutputStream();
    Banner.printOvercommitWarning(status, OperatorCommand.PLAIN, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("CPU 12/6"));
    assertFalse(output.contains("Memory"));
  }

  @Test
  void overcommitWarningNotOvercommittedPrintsNothing() {
    var status = new ResourceChecker.OvercommitStatus(4, 12, 8192, 32768);
    var out = new ByteArrayOutputStream();
    Banner.printOvercommitWarning(status, OperatorCommand.PLAIN, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.isEmpty());
  }

  @Test
  void alsoRunningShowsProjects() {
    var others =
        List.of(
            new ContainerManager.ContainerInfo(
                "client-b",
                new ContainerState.Running("10.0.0.2"),
                new ContainerManager.ResourceLimits("4", "8GB")));
    var out = new ByteArrayOutputStream();
    Banner.printAlsoRunning(others, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Also running"));
    assertTrue(output.contains("client-b"));
    assertTrue(output.contains("4 CPU"));
    assertTrue(output.contains("8GB"));
  }

  @Test
  void alsoRunningEmptyPrintsNothing() {
    var out = new ByteArrayOutputStream();
    Banner.printAlsoRunning(List.of(), new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.isEmpty());
  }

  @Test
  void projectTableShowsResourceColumns() {
    var containers =
        List.of(
            new ContainerManager.ContainerInfo(
                "acme",
                new ContainerState.Running("10.0.0.42"),
                new ContainerManager.ResourceLimits("4", "12GB")),
            new ContainerManager.ContainerInfo(
                "fintech",
                new ContainerState.Stopped(),
                new ContainerManager.ResourceLimits("2", "8GB")));
    var out = new ByteArrayOutputStream();
    Banner.printProjectTable(containers, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("CPU"));
    assertTrue(output.contains("MEM"));
    assertTrue(output.contains("12GB"));
    assertTrue(output.contains("8GB"));
  }

  @Test
  void projectTableAlignsBordersWithLongNames() {
    var containers =
        List.of(
            new ContainerManager.ContainerInfo(
                "singular-website-blog",
                new ContainerState.Running("10.145.172.48"),
                new ContainerManager.ResourceLimits("2", "4GB")),
            new ContainerManager.ContainerInfo(
                "manatee",
                new ContainerState.Running("10.145.172.50"),
                new ContainerManager.ResourceLimits("4", "16GB")));
    var out = new ByteArrayOutputStream();
    Banner.printProjectTable(containers, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    for (var line : output.split("\n")) {
      var pipeCount = line.chars().filter(c -> c == '\u2502').count();
      if (pipeCount > 0) {
        assertEquals(2, pipeCount, "Misaligned borders in: " + line);
      }
    }
    assertTrue(output.contains("singular-website-blog"));
    assertTrue(output.contains("manatee"));
  }

  @Test
  void agentReportShowsAllSections() {
    var report =
        new AgentReporter.Report(
            "acme-health",
            "Completed",
            "2026-03-02T01:00:00Z",
            "2026-03-02T04:42:00Z",
            "3h 42m",
            "sail/20260302-010000",
            List.of(
                new Spec(
                    "auth",
                    "test",
                    "Implement JWT",
                    SpecStatus.DONE,
                    null,
                    List.of(),
                    List.of(),
                    null,
                    null,
                    null,
                    null),
                new Spec(
                    "tests",
                    "test",
                    "Write tests",
                    SpecStatus.DONE,
                    null,
                    List.of("auth"),
                    List.of(),
                    null,
                    null,
                    null,
                    null),
                new Spec(
                    "docs",
                    "test",
                    "Update docs",
                    SpecStatus.PENDING,
                    null,
                    List.of(),
                    List.of(),
                    null,
                    null,
                    null,
                    null)),
            18,
            47,
            false,
            null,
            null,
            false,
            null,
            0);
    var out = new ByteArrayOutputStream();
    Banner.printAgentReport(
        "acme-health", "", report, OperatorCommand.PLAIN, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Agent Report"));
    assertTrue(output.contains("Completed"));
    assertTrue(output.contains("3h 42m"));
    assertTrue(output.contains("sail/20260302-010000"));
    assertTrue(output.contains("auth"));
    assertTrue(output.contains("Implement JWT"));
    assertTrue(output.contains("tests"));
    assertTrue(output.contains("docs"));
    assertTrue(output.contains("Update docs"));
    assertTrue(output.contains("18 commits"));
    assertTrue(output.contains("Not triggered"));
    assertTrue(output.contains("sail agent log"));
    assertTrue(output.contains("sail spec dispatch"));
  }

  @Test
  void agentReportGuardrailTriggered() {
    var report =
        new AgentReporter.Report(
            "acme",
            "Killed by guardrail",
            "2026-03-02T01:00:00Z",
            "2026-03-02T05:00:00Z",
            "4h 0m",
            "sail/snap",
            List.of(),
            45,
            240,
            true,
            "max_duration",
            "snapshot-and-stop",
            false,
            null,
            null);
    var out = new ByteArrayOutputStream();
    Banner.printAgentReport(
        "acme", "", report, OperatorCommand.PLAIN, new PrintStream(out), Ansi.OFF);
    var output = out.toString(StandardCharsets.UTF_8);

    assertTrue(output.contains("Killed by guardrail"));
    assertTrue(output.contains("Triggered"));
    assertTrue(output.contains("max_duration"));
    assertTrue(output.contains("snapshot-and-stop"));
  }

  private static String renderBanner(HostDetector.HostInfo info) {
    var out = new ByteArrayOutputStream();
    Banner.printHostDetection(info, new PrintStream(out), Ansi.OFF);
    return out.toString(StandardCharsets.UTF_8);
  }

  @Test
  void prettifyTaskExtractsSpecTitleFromDispatchPrelude() {
    var raw =
        "Your current spec: \"Bring cron module to 95% / 80% (and clients to 90%)\""
            + " (id: cron-coverage).\nTarget repo: manatee\nTarget agent: claude-code\n\nFull"
            + " description on next line";

    assertEquals("Bring cron module to 95% / 80% (and clients to 90%)", Banner.prettifyTask(raw));
  }

  @Test
  void prettifyTaskHandlesAdHocPrompt() {
    var raw = "Please refactor the auth module";
    assertEquals(raw, Banner.prettifyTask(raw));
  }

  @Test
  void prettifyTaskTruncatesLongAdHocPrompts() {
    var raw = "x".repeat(200);
    var out = Banner.prettifyTask(raw);

    assertEquals(63, out.length());
    assertTrue(out.endsWith("..."));
  }

  @Test
  void prettifyTaskHandlesEmptyAndNull() {
    assertEquals("", Banner.prettifyTask(null));
    assertEquals("", Banner.prettifyTask(""));
    assertEquals("", Banner.prettifyTask("   "));
  }

  @Test
  void prettifyTaskFallsBackWhenPreludeIsMalformed() {
    var raw = "Your current spec: \"unterminated";
    var out = Banner.prettifyTask(raw);

    assertTrue(out.startsWith("Your current spec:"));
  }

  @Test
  void formatElapsedShowsSecondsUnderAMinute() {
    var start = java.time.Instant.parse("2026-05-21T12:00:00Z");
    var now = start.plusSeconds(42);

    assertEquals("42s", Banner.formatElapsed(start.toString(), now));
  }

  @Test
  void formatElapsedShowsMinutesAndSecondsUnderAnHour() {
    var start = java.time.Instant.parse("2026-05-21T12:00:00Z");
    var now = start.plusSeconds(12 * 60 + 30);

    assertEquals("12m 30s", Banner.formatElapsed(start.toString(), now));
  }

  @Test
  void formatElapsedShowsHoursAndMinutesUnderADay() {
    var start = java.time.Instant.parse("2026-05-21T12:00:00Z");
    var now = start.plusSeconds(2 * 3600 + 14 * 60 + 5);

    assertEquals("2h 14m", Banner.formatElapsed(start.toString(), now));
  }

  @Test
  void formatElapsedShowsDaysAndHoursOverADay() {
    var start = java.time.Instant.parse("2026-05-21T12:00:00Z");
    var now = start.plusSeconds(3L * 86400 + 5 * 3600);

    assertEquals("3d 5h", Banner.formatElapsed(start.toString(), now));
  }

  @Test
  void formatElapsedClampsNegativeDurationsToZero() {
    var now = java.time.Instant.parse("2026-05-21T12:00:00Z");
    var start = now.plusSeconds(60);

    assertEquals("0s", Banner.formatElapsed(start.toString(), now));
  }

  @Test
  void formatElapsedReturnsEmptyOnInvalidInput() {
    var now = java.time.Instant.parse("2026-05-21T12:00:00Z");

    assertEquals("", Banner.formatElapsed(null, now));
    assertEquals("", Banner.formatElapsed("", now));
    assertEquals("", Banner.formatElapsed("not-a-date", now));
    assertEquals("", Banner.formatElapsed(now.toString(), null));
  }
}
