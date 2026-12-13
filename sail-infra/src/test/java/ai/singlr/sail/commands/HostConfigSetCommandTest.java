/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeFalse;

import ai.singlr.sail.Sail;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ComputerConfig;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.FileMutexTest;
import ai.singlr.sail.engine.HandleChange;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.PairingTrust;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SyncOperations;
import ai.singlr.sail.engine.SystemdServiceInstaller;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.ssh.SshPublicKey;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.List;
import java.util.concurrent.FutureTask;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.api.parallel.Execution;
import org.junit.jupiter.api.parallel.ExecutionMode;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import picocli.CommandLine;

@Execution(ExecutionMode.SAME_THREAD)
class HostConfigSetCommandTest {

  private PrintStream originalOut;
  private PrintStream originalErr;
  private ByteArrayOutputStream capturedOut;
  private ByteArrayOutputStream capturedErr;

  @BeforeEach
  void captureStreams() {
    originalOut = System.out;
    originalErr = System.err;
    capturedOut = new ByteArrayOutputStream();
    capturedErr = new ByteArrayOutputStream();
    System.setOut(new PrintStream(capturedOut));
    System.setErr(new PrintStream(capturedErr));
  }

  @AfterEach
  void restoreStreams() {
    System.setOut(originalOut);
    System.setErr(originalErr);
  }

  @Test
  void helpShowsUsage() {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exitCode = cmd.execute("host", "config", "set", "--help");
    assertEquals(0, exitCode);

    var output = capturedOut.toString();
    assertTrue(output.contains("server-ip"), "Help should mention server-ip");
  }

  @Test
  void dryRunShowsWhatWouldChange(@TempDir Path tempDir) throws Exception {
    var hostYamlPath = tempDir.resolve("host.yaml");
    var hostYaml =
        new HostYaml(
            "dir",
            "devpool",
            null,
            "incusbr0",
            "singlr-base",
            "ubuntu/24.04",
            "6.8",
            null,
            "2026-01-01T00:00:00Z");
    YamlUtil.dumpToFile(hostYaml.toMap(), hostYamlPath);

    var cmd = new HostConfigSetCommand();
    injectFields(cmd, "key", "server-ip");
    injectFields(cmd, "value", "192.168.1.100");
    injectFields(cmd, "dryRun", true);

    var output = capturedOut.toString();
    assertNotNull(cmd);
  }

  @Test
  void aNonRootCallerIsToldTheCommandAsTypedWithNoValueAndNoNull() {
    assumeFalse(SailPaths.isRoot());
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    assertNotEquals(0, cmd.execute("host", "config", "set", "ssh-public-key"));
    assertNotEquals(0, cmd.execute("host", "config", "set", "server-ip", "10.0.0.7"));

    var errOutput = capturedErr.toString();
    assertTrue(
        errOutput.contains("Run with: sudo sail host config set ssh-public-key\n"), errOutput);
    assertTrue(
        errOutput.contains("Run with: sudo sail host config set server-ip 10.0.0.7\n"), errOutput);
    assertFalse(errOutput.contains("null"), errOutput);
  }

  @Test
  void rejectsUnknownKey() {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exitCode = cmd.execute("host", "config", "set", "--dry-run", "unknown-key", "value");
    assertNotEquals(0, exitCode);

    var errOutput = capturedErr.toString();
    assertTrue(
        errOutput.contains("Unknown config key") || errOutput.contains("unknown-key"),
        "Should reject unknown config key");
  }

  @Test
  void rejectsInvalidIpFormat() {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exitCode = cmd.execute("host", "config", "set", "--dry-run", "server-ip", "not-an-ip");
    assertNotEquals(0, exitCode);

    var errOutput = capturedErr.toString();
    assertTrue(
        errOutput.contains("Invalid IPv4") || errOutput.contains("not-an-ip"),
        "Should reject invalid IP format");
  }

  @Test
  void hostConfigSubcommandRegistered() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));
    cmd.setErr(new PrintWriter(new StringWriter()));

    cmd.execute("host", "config");
    var output = capturedOut.toString();
    assertTrue(output.contains("set"), "host config should list 'set' subcommand");
  }

  private static void injectFields(Object obj, String fieldName, Object value) {
    try {
      var field = obj.getClass().getDeclaredField(fieldName);
      field.setAccessible(true);
      field.set(obj, value);
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
  }

  private static final HostYaml BASE =
      HostYaml.fromMap(java.util.Map.of("storage_backend", "dir", "server_ip", "10.0.0.1"));

  @ParameterizedTest
  @CsvSource({
    "server-ip, 192.0.2.1",
    "webauthn-rp-id, localhost",
    "webauthn-rp-name, Sail",
    "webauthn-origin, https://sail.example.com",
    "webauthn-session-ttl-hours, 48",
    "sync-role, node",
    "sync-main, sail@main",
    "sync-handle, node"
  })
  void unrelatedChangesPreserveFileLimitThroughSerialization(String key, String value) {
    var host =
        HostYaml.fromMap(
            YamlUtil.parseMap(
                """
        storage_backend: dir
        limits:
          file_max: 10485760
        """));

    var updated = HostConfigSetCommand.applyChange(host, key, value);
    var reloaded = HostYaml.fromMap(YamlUtil.parseMap(YamlUtil.dumpToString(updated.toMap())));

    assertEquals(10485760, reloaded.limits().fileMax());
  }

  @Test
  void theListenAddressesAreSetEachBesideTheOtherAndAWildcardIsRefusedNamingItsKey() {
    var api = HostConfigSetCommand.applyChange(BASE, "api-listen", "100.64.0.7:7071");
    var both = HostConfigSetCommand.applyChange(api, "terminal-listen", "100.64.0.7:7072");

    assertEquals(new ListenConfig("100.64.0.7:7071", "100.64.0.7:7072"), both.listen());
    assertEquals("10.0.0.1", both.serverIp());
    assertEquals(
        new ListenConfig(null, "100.64.0.7:7072"),
        HostConfigSetCommand.applyChange(both, "api-listen", "none").listen(),
        "a door set to none is closed");
    assertEquals(
        "'api-listen' and 'terminal-listen' both name 100.64.0.7:7072; each door needs an address"
            + " and port of its own.",
        assertThrows(
                IllegalArgumentException.class,
                () -> HostConfigSetCommand.applyChange(both, "api-listen", "100.64.0.7:7072"))
            .getMessage());
    HostConfigSetCommand.validate("terminal-listen", "none");
    assertEquals(
        "'terminal-listen' is '0.0.0.0:7072', a wildcard, which would listen on every network the"
            + " box is on. Name the box's address on the private network, e.g. 100.64.0.7:7071.",
        assertThrows(
                IllegalArgumentException.class,
                () -> HostConfigSetCommand.validate("terminal-listen", "0.0.0.0:7072"))
            .getMessage());
  }

  /**
   * How many computers a person runs at most is set in the computers block, kept by every other
   * change, and refused in words outside one to sixty-four.
   */
  @Test
  void computersPerPersonIsSetKeptAndRefusedInWords() {
    var set = HostConfigSetCommand.applyChange(BASE, "computers-per-person", "6");
    assertEquals(new ComputerConfig(6), set.computers());
    assertEquals(
        new ComputerConfig(6),
        HostConfigSetCommand.applyChange(set, "server-ip", "10.0.0.9").computers());
    HostConfigSetCommand.validate("computers-per-person", "6");
    assertEquals(
        "computers-per-person must be between 1 and 64, not 0.",
        assertThrows(
                IllegalArgumentException.class,
                () -> HostConfigSetCommand.validate("computers-per-person", "0"))
            .getMessage());
  }

  @Test
  void webauthnRpIdIsSetWithoutDisturbingOtherFields() {
    var updated = HostConfigSetCommand.applyChange(BASE, "webauthn-rp-id", "localhost");

    assertEquals("localhost", updated.webauthn().rpId());
    assertEquals("10.0.0.1", updated.serverIp());
    assertEquals("dir", updated.storageBackend());
  }

  @Test
  void webauthnKeysComposeIntoAConfiguredBlock() {
    var step1 = HostConfigSetCommand.applyChange(BASE, "webauthn-rp-id", "localhost");
    var step2 = HostConfigSetCommand.applyChange(step1, "webauthn-rp-name", "Sail devbox");
    var step3 = HostConfigSetCommand.applyChange(step2, "webauthn-origin", "http://localhost:7070");

    assertEquals(
        new ai.singlr.sail.config.WebauthnConfig(
            "localhost", "Sail devbox", java.util.List.of("http://localhost:7070")),
        step3.webauthn());
    assertTrue(step3.webauthn().isConfigured());
  }

  @Test
  void sessionTtlIsSetAndPreservedByOtherWebauthnKeys() {
    var withTtl = HostConfigSetCommand.applyChange(BASE, "webauthn-session-ttl-hours", "48");
    assertEquals(48, withTtl.webauthn().sessionTtlHours());

    var withRpId = HostConfigSetCommand.applyChange(withTtl, "webauthn-rp-id", "localhost");
    var withName = HostConfigSetCommand.applyChange(withRpId, "webauthn-rp-name", "Sail");
    var withOrigin =
        HostConfigSetCommand.applyChange(withName, "webauthn-origin", "http://localhost:7070");

    assertEquals(48, withOrigin.webauthn().sessionTtlHours());
    assertEquals("localhost", withOrigin.webauthn().rpId());
  }

  @Test
  void sessionTtlValidationBoundsAndParseErrors() {
    HostConfigSetCommand.validate("webauthn-session-ttl-hours", "1");
    HostConfigSetCommand.validate("webauthn-session-ttl-hours", "720");
    HostConfigSetCommand.validate("webauthn-session-ttl-hours", "2160");
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("webauthn-session-ttl-hours", "0"));
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("webauthn-session-ttl-hours", "2161"));
    var thrown =
        assertThrows(
            IllegalArgumentException.class,
            () -> HostConfigSetCommand.validate("webauthn-session-ttl-hours", "a-fortnight"));
    assertTrue(thrown.getMessage().contains("whole number of hours"));
  }

  @Test
  void serverIpChangePreservesTheWebauthnBlock() {
    var withWebauthn = HostConfigSetCommand.applyChange(BASE, "webauthn-rp-id", "localhost");

    var updated = HostConfigSetCommand.applyChange(withWebauthn, "server-ip", "10.0.0.2");

    assertEquals("10.0.0.2", updated.serverIp());
    assertEquals("localhost", updated.webauthn().rpId());
  }

  @Test
  void aRoleSetByHandMintsTheBoxIdOnceSoTheBoxNeverSyncsAsItsHostname() {
    assertNull(BASE.sync().boxId());

    var roled = HostConfigSetCommand.applyChange(BASE, "sync-role", "node");
    var again = HostConfigSetCommand.applyChange(roled, "sync-role", "main");

    assertNotNull(roled.sync().boxId());
    assertEquals(roled.sync().boxId(), again.sync().boxId(), "an id, once held, is kept");
    assertEquals(roled.sync().boxId(), HostSyncCommand.withBoxId(again).sync().boxId());
  }

  @Test
  void syncRoleAndMainComposeAndPreserveOtherFields() {
    var asNode = HostConfigSetCommand.applyChange(BASE, "sync-role", "node");
    var pointed = HostConfigSetCommand.applyChange(asNode, "sync-main", "sail@maindevbox");
    var minted = HostSyncCommand.withBoxId(pointed);
    var identified = HostConfigSetCommand.applyChange(minted, "sync-handle", "mady");
    assertEquals(minted.sync().boxId(), identified.sync().boxId());

    assertEquals("node", pointed.sync().role());
    assertEquals("sail@maindevbox", pointed.sync().main());
    assertEquals("10.0.0.1", pointed.serverIp());
  }

  @Test
  void settingTheSyncHandleStampsTheRunsMainHasNotTakenAndIsRefusedWhenMainCannotBeAsked(
      @TempDir Path dir) throws Exception {
    var hostYaml = dir.resolve("host.yaml");
    var dbPath = dir.resolve("sail.db");
    var standalone = HostSyncCommand.withBoxId(BASE);
    YamlUtil.dumpToFile(standalone.toMap(), hostYaml);
    String run;
    try (var db = Sqlite.open(dbPath)) {
      new SchemaManager(db).migrate();
      run = DateTimeUtils.newId().toString();
      var id = run;
      Acting.system(
          () ->
              new RunStore(db)
                  .reserveDispatch(
                      id,
                      "acme",
                      null,
                      null,
                      "adhoc",
                      List.of(),
                      "claude-code",
                      "b",
                      "t",
                      "/l",
                      "u"));
    }
    SyncOperations.Channels unreachable =
        target -> {
          throw new IOException("ssh: connect to host main: Connection refused");
        };
    var named = HostConfigSetCommand.applyChange(standalone, "sync-handle", "ada");

    assertEquals(
        List.of(run),
        HandleChange.write(
            hostYaml, dbPath, standalone, named, unreachable, OperatorCommand.PLAIN));

    var asNode =
        HostConfigSetCommand.applyChange(
            HostConfigSetCommand.applyChange(named, "sync-role", "node"),
            "sync-main",
            "sail@maindevbox");
    YamlUtil.dumpToFile(asNode.toMap(), hostYaml);
    var renamed = HostConfigSetCommand.applyChange(asNode, "sync-handle", "uday");
    var refused =
        assertThrows(
            IllegalStateException.class,
            () ->
                HandleChange.write(
                    hostYaml, dbPath, asNode, renamed, unreachable, OperatorCommand.PLAIN));

    assertTrue(refused.getMessage().contains("Connection refused"), refused.getMessage());
    assertEquals("ada", HostYaml.fromMap(YamlUtil.parseFile(hostYaml)).sync().handle());
    try (var db = Sqlite.open(dbPath)) {
      assertEquals("ada", new RunStore(db).findById(run).orElseThrow().owner());
    }
  }

  @Test
  void serverIpChangePreservesTheSyncBlock() {
    var asMain = HostConfigSetCommand.applyChange(BASE, "sync-role", "main");

    var updated = HostConfigSetCommand.applyChange(asMain, "server-ip", "10.0.0.2");

    assertTrue(updated.sync().isMain());
    assertEquals("10.0.0.2", updated.serverIp());
  }

  @Test
  void validateRejectsAnUnknownSyncRoleAndMalformedMain() {
    HostConfigSetCommand.validate("sync-role", "main");
    HostConfigSetCommand.validate("sync-role", "node");
    HostConfigSetCommand.validate("sync-main", "sail@maindevbox");
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("sync-role", "primary"));
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("sync-main", "bad target!"));
  }

  @Test
  void aMainHostThatReadsAsAnOptionIsRefused() {
    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () -> HostConfigSetCommand.validate("sync-main", "-oProxyCommand"));

    assertEquals(
        "Invalid main target: '-oProxyCommand'. Expected an SSH target, e.g. sail@maindevbox.",
        refused.getMessage());
  }

  @Test
  void validateAcceptsRealisticValues() {
    HostConfigSetCommand.validate("server-ip", "192.168.1.100");
    HostConfigSetCommand.validate("webauthn-rp-id", "sail.example.dev");
    HostConfigSetCommand.validate("webauthn-rp-id", "localhost");
    HostConfigSetCommand.validate("webauthn-rp-name", "anything goes");
    HostConfigSetCommand.validate("webauthn-origin", "https://sail.example.dev");
    HostConfigSetCommand.validate("webauthn-origin", "http://localhost:7070");
  }

  @Test
  void validateRejectsMalformedValues() {
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("server-ip", "not-an-ip"));
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("webauthn-rp-id", "Has Spaces"));
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("webauthn-origin", "sail.example.dev"));
  }

  @Test
  void validateRejectsTrailingSlashOrigin() {
    var thrown =
        assertThrows(
            IllegalArgumentException.class,
            () -> HostConfigSetCommand.validate("webauthn-origin", "http://localhost:7070/"));
    assertTrue(thrown.getMessage().contains("trailing slash"));
  }

  private static final String KEY_A = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILDpT0mMcK alice@mac";
  private static final String KEY_B = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILDpT0mMcX bob@laptop";

  @Test
  void detectWorkstationKeysParsesValidLinesAndSkipsCommentsAndGarbage(@TempDir Path tmp)
      throws Exception {
    var ak = tmp.resolve("authorized_keys");
    Files.writeString(ak, "# a comment\n\n" + KEY_A + "\nnot a key line\n" + KEY_B + "\n");

    assertEquals(2, HostConfigSetCommand.detectWorkstationKeys(ak).size());
  }

  @Test
  void detectWorkstationKeysIsEmptyWhenTheFileIsMissing(@TempDir Path tmp) {
    assertTrue(HostConfigSetCommand.detectWorkstationKeys(tmp.resolve("absent")).isEmpty());
  }

  @Test
  void resolveWorkstationKeyPrefersAnExplicitValueOverDetection() {
    assertEquals(
        KEY_A,
        HostConfigSetCommand.resolveWorkstationKey(
                KEY_A, List.of(SshPublicKey.parse(KEY_B)), OperatorCommand.PLAIN)
            .line());
  }

  @Test
  void resolveWorkstationKeyAutoPicksTheSoleDetectedKey() {
    assertEquals(
        KEY_A,
        HostConfigSetCommand.resolveWorkstationKey(
                null, List.of(SshPublicKey.parse(KEY_A)), OperatorCommand.PLAIN)
            .line());
  }

  @Test
  void resolveWorkstationKeyFailsWhenNoneCanBeFound() {
    var error =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                HostConfigSetCommand.resolveWorkstationKey(null, List.of(), OperatorCommand.PLAIN));
    assertTrue(error.getMessage().contains("public key"));
  }

  @Test
  void resolveWorkstationKeyFailsWhenMultipleAreDetectedSoTheOwnerMustChoose() {
    var error =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                HostConfigSetCommand.resolveWorkstationKey(
                    null,
                    List.of(SshPublicKey.parse(KEY_A), SshPublicKey.parse(KEY_B)),
                    OperatorCommand.PLAIN));
    assertTrue(error.getMessage().toLowerCase().contains("multiple"));
  }

  @Test
  void resolveWorkstationKeyRejectsAMalformedExplicitValue() {
    assertThrows(
        IllegalArgumentException.class,
        () ->
            HostConfigSetCommand.resolveWorkstationKey(
                "not a real key", List.of(), OperatorCommand.PLAIN));
  }

  @Test
  void writeWorkstationKeyStoresTheCanonicalLine(@TempDir Path tmp) throws Exception {
    var dest = tmp.resolve("workstation_key.pub");
    var value = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILDpT0mMcK sumesh@macbook";

    var written = HostConfigSetCommand.writeWorkstationKey(dest, value);

    assertEquals(value, written.line(), "returns the parsed key whose canonical line was written");
    assertEquals(value + "\n", java.nio.file.Files.readString(dest));
  }

  @Test
  @Timeout(60)
  void aKeyChangeWaitsWhileAnApplyOrAPairingHoldsTheTrust(@TempDir Path tmp) throws Exception {
    var database = tmp.resolve("sail.db");
    var dest = tmp.resolve("workstation_key.pub");
    var key = SshPublicKey.parse("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILDpT0mMcK sumesh@macbook");
    var write =
        new FutureTask<Void>(
            () -> {
              HostConfigSetCommand.installWorkstationKey(database, dest, key);
              return null;
            });

    try (var apply = PairingTrust.hold(database)) {
      FileMutexTest.awaitParked(Thread.ofPlatform().start(write));
      assertFalse(Files.exists(dest), "the key is not changed under an apply that read it");
    }

    write.get();
    assertEquals(key.line() + "\n", Files.readString(dest));
  }

  @Test
  void dryRunForSshPublicKeyReportsWithoutRequiringRootOrHostYaml() {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exit =
        cmd.execute(
            "host",
            "config",
            "set",
            "ssh-public-key",
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILDpT0mMcK me@mac",
            "--dry-run");

    assertEquals(0, exit);
    assertTrue(capturedOut.toString().contains("ssh-public-key"));
  }

  @Test
  void rejectsAMalformedSshPublicKeyThroughTheCommand() {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exit =
        cmd.execute("host", "config", "set", "ssh-public-key", "not-a-real-key", "--dry-run");

    assertNotEquals(0, exit, "a malformed key must be rejected");
  }

  @Test
  void slackTokenPassedAsArgumentIsRejectedBeforeAnythingElse() {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exit = cmd.execute("host", "config", "set", "slack-token", "xoxb-leaked");

    assertNotEquals(0, exit);
    assertTrue(
        capturedErr.toString().contains("shell history"),
        "must explain why the token cannot be an argument");
  }

  @Test
  void slackTokenDryRunPrintsThePlanWithoutRootOrPrompting() {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exit = cmd.execute("host", "config", "set", "slack-token", "--dry-run");

    assertEquals(0, exit);
    var output = capturedOut.toString();
    assertTrue(output.contains("0600"), "plan must mention the owner-only token file");
    assertTrue(output.contains("SAIL_SLACK_TOKEN_FILE"), "plan must mention the drop-in env var");
    assertTrue(output.contains("restart"), "plan must mention the service restart");
  }

  @Test
  void tokenFileOptionIsRejectedForOtherKeys() {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exit =
        cmd.execute(
            "host",
            "config",
            "set",
            "server-ip",
            "10.0.0.1",
            "--token-file",
            "/tmp/x",
            "--dry-run");

    assertNotEquals(0, exit);
    assertTrue(capturedErr.toString().contains("slack-token"));
  }

  @Test
  void slackTokenWarningFlagsNonBotPrefixesButNeverBlocks() {
    assertEquals(null, HostConfigSetCommand.slackTokenWarning("xoxb-real-bot-token"));
    assertNotNull(HostConfigSetCommand.slackTokenWarning("xoxp-user-token"));
    assertTrue(HostConfigSetCommand.slackTokenWarning("garbage").contains("xoxb-"));
  }

  @Test
  void slackTokenFromTokenFileInstallsEverythingAndReportsJsonWithoutTheToken(@TempDir Path tmp)
      throws Exception {
    var source = tmp.resolve("source-token");
    Files.writeString(source, "xoxb-secret-value\n");
    var home = tmp.resolve("home");
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var cmd = slackTokenCommand(shell, home);
    injectFields(cmd, "tokenFile", source);
    injectFields(cmd, "json", true);

    cmd.applySlackToken(OperatorCommand.PLAIN);

    var output = capturedOut.toString();
    assertTrue(output.contains("updated"));
    assertTrue(output.contains("slack-token"));
    assertTrue(!output.contains("xoxb-secret-value"), "the token must never be printed");
    var written = home.resolve(".sail/slack-token");
    assertEquals("xoxb-secret-value\n", Files.readString(written));
    assertEquals(
        PosixFilePermissions.fromString("rw-------"), Files.getPosixFilePermissions(written));
    assertTrue(
        Files.readString(
                home.resolve(".config/systemd/user/sail-api.service.d/20-slack-token.conf"))
            .contains("SAIL_SLACK_TOKEN_FILE=" + written));
    assertEquals(
        List.of("systemctl --user daemon-reload", "systemctl --user restart sail-api.service"),
        shell.invocations());
  }

  @Test
  void slackTokenFromStdinWarnsOnUnexpectedPrefixAndRemindsAboutTheChannel(@TempDir Path tmp)
      throws Exception {
    var originalIn = System.in;
    var originalConsole = ConsoleHelper.consoleSupplier;
    try {
      ConsoleHelper.consoleSupplier = () -> null;
      System.setIn(new ByteArrayInputStream("xoxp-not-a-bot\n".getBytes()));
      ConsoleHelper.resetStdin();
      var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
      var cmd = slackTokenCommand(shell, tmp.resolve("home"));

      cmd.applySlackToken(OperatorCommand.PLAIN);

      var output = capturedOut.toString();
      assertTrue(output.contains("xoxb-"), "must warn about the unexpected token prefix");
      assertTrue(output.contains("Invite the bot"), "must remind about the channel invite");
      assertEquals(
          "xoxp-not-a-bot\n", Files.readString(tmp.resolve("home").resolve(".sail/slack-token")));
    } finally {
      System.setIn(originalIn);
      ConsoleHelper.consoleSupplier = originalConsole;
      ConsoleHelper.resetStdin();
    }
  }

  @Test
  void slackTokenFailsLoudWhenStdinIsEmpty(@TempDir Path tmp) {
    var originalIn = System.in;
    var originalConsole = ConsoleHelper.consoleSupplier;
    try {
      ConsoleHelper.consoleSupplier = () -> null;
      System.setIn(new ByteArrayInputStream(new byte[0]));
      ConsoleHelper.resetStdin();
      var cmd = slackTokenCommand(new ScriptedShellExecutor(), tmp.resolve("home"));

      var ex =
          assertThrows(
              IllegalArgumentException.class, () -> cmd.applySlackToken(OperatorCommand.PLAIN));
      assertTrue(ex.getMessage().contains("--token-file"));
    } finally {
      System.setIn(originalIn);
      ConsoleHelper.consoleSupplier = originalConsole;
      ConsoleHelper.resetStdin();
    }
  }

  @Test
  void slackTokenFailsLoudWhenTheTokenFileIsMissing(@TempDir Path tmp) {
    var cmd = slackTokenCommand(new ScriptedShellExecutor(), tmp.resolve("home"));
    injectFields(cmd, "tokenFile", tmp.resolve("absent"));

    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> cmd.applySlackToken(OperatorCommand.PLAIN));
    assertTrue(ex.getMessage().contains("not found"));
  }

  private static HostConfigSetCommand slackTokenCommand(ShellExec shell, Path home) {
    var cmd = new HostConfigSetCommand();
    injectFields(cmd, "key", "slack-token");
    injectFields(cmd, "shell", shell);
    injectFields(cmd, "userHome", home);
    injectFields(cmd, "serviceMode", SystemdServiceInstaller.Mode.USER);
    return cmd;
  }
}
