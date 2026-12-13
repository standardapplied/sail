/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ComputerConfig;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.WebauthnConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ContainerAuthorizedKeys;
import ai.singlr.sail.engine.DaemonSecretInstaller;
import ai.singlr.sail.engine.HandleChange;
import ai.singlr.sail.engine.NetworkDetector;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.PairingTrust;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.SshSyncChannel;
import ai.singlr.sail.engine.SystemdServiceInstaller;
import ai.singlr.sail.engine.WorkstationIdentity;
import ai.singlr.sail.ssh.SshPublicKey;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Model.CommandSpec;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;
import picocli.CommandLine.Spec;

@Command(
    name = "set",
    description = "Update a host configuration value.",
    mixinStandardHelpOptions = true)
public final class HostConfigSetCommand implements Runnable {

  @Spec private CommandSpec spec;

  private static final Set<String> SETTABLE_KEYS =
      Set.of(
          "server-ip",
          "ssh-public-key",
          "webauthn-rp-id",
          "webauthn-rp-name",
          "webauthn-origin",
          "webauthn-session-ttl-hours",
          "sync-role",
          "sync-main",
          "sync-handle",
          "slack-token",
          ListenConfig.API,
          ListenConfig.TERMINAL,
          ComputerConfig.PER_PERSON_KEY);
  private static final Set<String> WEBAUTHN_KEYS =
      Set.of("webauthn-rp-id", "webauthn-rp-name", "webauthn-origin", "webauthn-session-ttl-hours");
  private static final Pattern RP_ID = Pattern.compile("[a-z0-9]([a-z0-9.-]*[a-z0-9])?");
  private static final Pattern ORIGIN = Pattern.compile("https?://\\S+[^/]");
  private static final Pattern SSH_TARGET =
      Pattern.compile("([a-z_][a-z0-9_-]*@)?[a-zA-Z0-9][a-zA-Z0-9.-]*");

  @Parameters(index = "0", description = "Configuration key (e.g. 'server-ip', 'webauthn-rp-id').")
  private String key;

  @Parameters(
      index = "1",
      arity = "0..1",
      description =
          "Value to set. Omit for ssh-public-key to auto-detect it from your authorized_keys."
              + " Never pass a value for slack-token — it is read from a hidden prompt, a stdin"
              + " pipe, or --token-file.")
  private String value;

  @Option(
      names = "--token-file",
      description = "Read the slack-token value from this file instead of prompting.")
  private Path tokenFile;

  @Option(names = "--dry-run", description = "Print what would change without writing.")
  private boolean dryRun;

  @Option(names = "--json", description = "Output in JSON format.")
  private boolean json;

  ShellExec shell;
  Path userHome;
  SystemdServiceInstaller.Mode serviceMode;

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  private void execute() throws Exception {
    var operator = OperatorCommand.here();
    if (!SETTABLE_KEYS.contains(key)) {
      throw new IllegalArgumentException(
          "Unknown config key: '" + key + "'. Settable keys: " + String.join(", ", SETTABLE_KEYS));
    }

    if ("slack-token".equals(key)) {
      applySlackToken(operator);
      return;
    }
    if (tokenFile != null) {
      throw new IllegalArgumentException("The --token-file option applies only to 'slack-token'.");
    }

    if (!dryRun && !ConsoleHelper.isRoot()) {
      throw RootRequired.refusal(spec);
    }

    if ("ssh-public-key".equals(key)) {
      applyWorkstationKey(operator);
      return;
    }

    if (Strings.isBlank(value)) {
      throw new IllegalArgumentException("A value is required for '" + key + "'.");
    }
    validate(key, value);

    var hostYamlPath = SailPaths.hostConfigPath();
    if (!Files.exists(hostYamlPath)) {
      throw HostInitCommand.notInitialized(operator);
    }
    var hostYaml = HostYaml.fromMap(YamlUtil.parseFile(hostYamlPath));

    var updated = applyChange(hostYaml, key, value);

    if (dryRun) {
      System.out.println("[dry-run] Would update " + key + " = " + value + " in " + hostYamlPath);
      return;
    }

    var stamped =
        HandleChange.write(
            hostYamlPath,
            SailPaths.controlPlaneDb(),
            hostYaml,
            updated,
            SshSyncChannel::open,
            operator);

    if (json) {
      var map = new LinkedHashMap<String, Object>();
      map.put("key", key);
      map.put("value", value);
      map.put("status", "updated");
      map.put("runs_stamped", stamped.size());
      System.out.println(YamlUtil.dumpJson(map));
      return;
    }

    System.out.println(Ansi.AUTO.string("  @|bold,green ✓|@ " + key + " = " + value));
    if (!stamped.isEmpty()) {
      System.out.println(
          Ansi.AUTO.string(
              "  @|faint Stamped "
                  + stamped.size()
                  + " run(s) main has not taken with this box's handle.|@"));
    }
    if (WEBAUTHN_KEYS.contains(key)
        || ListenConfig.API.equals(key)
        || ComputerConfig.PER_PERSON_KEY.equals(key)) {
      System.out.println(
          Ansi.AUTO.string("  @|faint Restart to apply: sudo systemctl restart sail-api|@"));
    }
    if (ListenConfig.TERMINAL.equals(key)) {
      System.out.println(
          Ansi.AUTO.string(
              "  @|faint Restart to apply: sudo systemctl restart sail-api sail-pty-host|@"));
    }
  }

  /**
   * Sets the daemon's Slack bot token: owner-only token file, systemd drop-in publishing {@code
   * SAIL_SLACK_TOKEN_FILE}, service restart. The token is never accepted as an argument so it
   * cannot leak into shell history or the process list. Package-private so the full flow is
   * unit-tested with an injected shell, home, and mode instead of root and a live systemd.
   */
  void applySlackToken(OperatorCommand operator) throws Exception {
    if (Strings.isNotBlank(value)) {
      throw new IllegalArgumentException(
          "Never pass the token as an argument — it would land in shell history and the process"
              + " list. Run without a value for a hidden prompt, pipe the token on stdin, or use"
              + " --token-file <path>.");
    }
    var secret = DaemonSecretInstaller.SLACK_TOKEN;
    var mode = resolvedServiceMode();
    var installer = new DaemonSecretInstaller(resolvedShell(), mode, resolvedUserHome(), operator);

    if (dryRun) {
      var systemctl = mode == SystemdServiceInstaller.Mode.USER ? "systemctl --user" : "systemctl";
      System.out.println(
          "[dry-run] Would write the Slack bot token to "
              + installer.secretFilePath(secret)
              + " (mode 0600)");
      System.out.println(
          "[dry-run] Would write "
              + installer.dropInPath(secret)
              + " (Environment="
              + secret.envVar()
              + "="
              + installer.secretFilePath(secret)
              + ")");
      System.out.println(
          "[dry-run] Would run: "
              + systemctl
              + " daemon-reload (only if the drop-in changed) && "
              + systemctl
              + " restart "
              + SystemdServiceInstaller.UNIT_NAME);
      return;
    }

    var token = acquireSlackToken();
    var warning = slackTokenWarning(token);
    var applied = installer.install(secret, token);

    if (json) {
      var map = new LinkedHashMap<String, Object>();
      map.put("key", key);
      map.put("tokenFile", applied.secretFile().toString());
      map.put("dropIn", applied.dropIn().toString());
      map.put("dropInChanged", applied.dropInChanged());
      map.put("restarted", true);
      map.put("status", "updated");
      if (warning != null) {
        map.put("warning", warning);
      }
      System.out.println(YamlUtil.dumpJson(map));
      return;
    }

    if (warning != null) {
      System.out.println(Ansi.AUTO.string("  @|yellow ⚠|@ " + warning));
    }
    System.out.println(
        Ansi.AUTO.string("  @|bold,green ✓|@ slack-token set (" + applied.secretFile() + ")"));
    System.out.println(
        Ansi.AUTO.string("  @|bold,green ✓|@ sail-api restarted with " + secret.envVar() + " set"));
    System.out.println(
        Ansi.AUTO.string(
            "  @|faint Invite the bot to the configured Slack channel or posts will fail.|@"));
  }

  private String acquireSlackToken() throws IOException {
    var token = Objects.toString(readRawSlackToken(), "").strip();
    if (token.isEmpty()) {
      throw new IllegalArgumentException(
          "No token provided. Enter it at the prompt, pipe it on stdin, or pass --token-file"
              + " <path>.");
    }
    return token;
  }

  private String readRawSlackToken() throws IOException {
    if (tokenFile != null) {
      if (!Files.isRegularFile(tokenFile)) {
        throw new IllegalArgumentException("Token file not found: " + tokenFile);
      }
      return Files.readString(tokenFile);
    }
    if (ConsoleHelper.hasConsole()) {
      return ConsoleHelper.readPassword("  Slack bot token (input hidden): ");
    }
    return ConsoleHelper.readLine();
  }

  static String slackTokenWarning(String token) {
    return token.startsWith("xoxb-")
        ? null
        : "Token does not start with 'xoxb-' (a Slack bot token). Setting it anyway — if it is"
            + " wrong, the first post will fail loudly in the sail-api journal.";
  }

  private ShellExec resolvedShell() {
    return Objects.requireNonNullElseGet(shell, () -> new ShellExecutor(false));
  }

  private Path resolvedUserHome() {
    return Objects.requireNonNullElseGet(userHome, () -> Path.of(System.getProperty("user.home")));
  }

  private SystemdServiceInstaller.Mode resolvedServiceMode() {
    if (serviceMode != null) {
      return serviceMode;
    }
    return ConsoleHelper.isRoot()
        ? SystemdServiceInstaller.Mode.SYSTEM
        : SystemdServiceInstaller.Mode.USER;
  }

  private void applyWorkstationKey(OperatorCommand operator) throws IOException {
    var dest = SailPaths.workstationPublicKeyPath();
    var chosen =
        resolveWorkstationKey(value, detectWorkstationKeys(authorizedKeysPath()), operator);
    if (dryRun) {
      System.out.println(
          "[dry-run] Would set ssh-public-key (" + chosen.fingerprint() + ") in " + dest);
      return;
    }
    var replaced =
        WorkstationIdentity.registeredAt(dest)
            .filter(old -> !old.fingerprint().equals(chosen.fingerprint()));
    installWorkstationKey(SailPaths.controlPlaneDb(), dest, chosen);
    List<String> unreached;
    try {
      unreached =
          ContainerAuthorizedKeys.rekeyWorkstation(
              new ShellExecutor(false),
              SailPaths.controlPlaneDb(),
              HostSync.handle(),
              replaced,
              chosen,
              operator);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new IOException("Interrupted while the containers took the new key.", e);
    }
    if (json) {
      var map = new LinkedHashMap<String, Object>();
      map.put("key", key);
      map.put("value", chosen.line());
      map.put("status", "updated");
      map.put("unreached", unreached);
      System.out.println(YamlUtil.dumpJson(map));
      return;
    }
    System.out.println(
        Ansi.AUTO.string("  @|bold,green ✓|@ ssh-public-key set (" + chosen.fingerprint() + ")"));
    unreached.forEach(line -> System.out.println(Ansi.AUTO.string("  @|yellow ⚠|@ ") + line));
  }

  /**
   * The box owner's workstation key: the explicit value if given, else the sole key already
   * authorized to SSH into this box (their laptop key). Fails loud when none or several are found
   * so the owner is never guessed for.
   */
  static SshPublicKey resolveWorkstationKey(
      String explicitValue, List<SshPublicKey> detected, OperatorCommand operator) {
    if (Strings.isNotBlank(explicitValue)) {
      return SshPublicKey.parse(explicitValue);
    }
    if (detected.size() == 1) {
      return detected.getFirst();
    }
    if (detected.isEmpty()) {
      throw new IllegalArgumentException(
          "No workstation public key found in your authorized_keys. Pass the one you connect"
              + " with:\n  "
              + operator.sail("host config set ssh-public-key \"<your public key>\""));
    }
    var options =
        detected.stream()
            .map(
                k ->
                    "  - "
                        + k.fingerprint()
                        + (Strings.isBlank(k.comment()) ? "" : " " + k.comment()))
            .collect(Collectors.joining("\n"));
    throw new IllegalArgumentException(
        "Multiple keys are authorized on this box; pass the one you connect with:\n" + options);
  }

  /** The keys already authorized to SSH into this box (the invoking user's authorized_keys). */
  static List<SshPublicKey> detectWorkstationKeys(Path authorizedKeys) {
    if (!Files.isRegularFile(authorizedKeys)) {
      return List.of();
    }
    try {
      return Files.readAllLines(authorizedKeys).stream()
          .map(String::strip)
          .filter(line -> !line.isEmpty() && !line.startsWith("#"))
          .map(HostConfigSetCommand::parseQuietly)
          .flatMap(Optional::stream)
          .toList();
    } catch (IOException e) {
      return List.of();
    }
  }

  private static Optional<SshPublicKey> parseQuietly(String line) {
    try {
      return Optional.of(SshPublicKey.parse(line));
    } catch (RuntimeException e) {
      return Optional.empty();
    }
  }

  /**
   * The invoking user's authorized_keys: the sudo caller's when elevated, else the process user's.
   */
  private static Path authorizedKeysPath() {
    return SailPaths.invokingHome().resolve(".ssh").resolve("authorized_keys");
  }

  /**
   * Validates and writes an explicit workstation key value, returning the parsed key.
   * Package-private so the parse/write behaviour is unit-tested without root or a real host.
   */
  static SshPublicKey writeWorkstationKey(Path dest, String value) throws IOException {
    return writeKey(dest, SshPublicKey.parse(value));
  }

  /**
   * Writes {@code key} to {@code dest} under {@link PairingTrust} of the control plane at {@code
   * database}: a {@code project apply} holds it from reading the workstation key to installing it,
   * so it never reads the key on one side of this change and installs it on the other.
   */
  static void installWorkstationKey(Path database, Path dest, SshPublicKey key) throws IOException {
    try (var held = PairingTrust.hold(database)) {
      writeKey(dest, key);
    }
  }

  private static SshPublicKey writeKey(Path dest, SshPublicKey key) throws IOException {
    SailPaths.ensureDataDir(dest.getParent());
    Files.writeString(dest, key.line() + "\n");
    Files.setPosixFilePermissions(
        dest,
        Set.of(
            PosixFilePermission.OWNER_READ,
            PosixFilePermission.OWNER_WRITE,
            PosixFilePermission.GROUP_READ,
            PosixFilePermission.OTHERS_READ));
    return key;
  }

  static void validate(String key, String value) {
    switch (key) {
      case "server-ip" -> {
        if (!NetworkDetector.isValidIpv4(value)) {
          throw new IllegalArgumentException(
              "Invalid IPv4 address: '" + value + "'. Expected format: 192.168.1.100");
        }
      }
      case "webauthn-rp-id" -> {
        if (!RP_ID.matcher(value).matches()) {
          throw new IllegalArgumentException(
              "Invalid RP id: '"
                  + value
                  + "'. Expected a lowercase hostname, e.g. sail.example.dev or localhost.");
        }
      }
      case "webauthn-origin" -> {
        if (!ORIGIN.matcher(value).matches()) {
          throw new IllegalArgumentException(
              "Invalid origin: '"
                  + value
                  + "'. Expected e.g. https://sail.example.dev (no trailing slash — browsers"
                  + " send the origin without one, and the match is exact).");
        }
      }
      case "webauthn-session-ttl-hours" -> parseSessionTtlHours(value);
      case ListenConfig.API, ListenConfig.TERMINAL -> ListenConfig.none().with(key, value);
      case ComputerConfig.PER_PERSON_KEY -> ComputerConfig.ofPerPerson(value);
      case "sync-role" -> {
        if (!SyncConfig.ROLE_MAIN.equals(value) && !SyncConfig.ROLE_NODE.equals(value)) {
          throw new IllegalArgumentException(
              "Invalid sync role: '" + value + "'. Expected 'main' or 'node'.");
        }
      }
      case "sync-main" -> {
        if (!SSH_TARGET.matcher(value).matches()) {
          throw new IllegalArgumentException(
              "Invalid main target: '"
                  + value
                  + "'. Expected an SSH target, e.g. sail@maindevbox.");
        }
      }
      default -> {}
    }
  }

  static HostYaml applyChange(HostYaml current, String key, String value) {
    var webauthn = current.webauthn();
    var sync = current.sync();
    return switch (key) {
      case "server-ip" -> current.withServerIp(value);
      case "webauthn-rp-id" ->
          current.withWebauthn(
              new WebauthnConfig(
                  value, webauthn.rpName(), webauthn.origins(), webauthn.sessionTtlHours()));
      case "webauthn-rp-name" ->
          current.withWebauthn(
              new WebauthnConfig(
                  webauthn.rpId(), value, webauthn.origins(), webauthn.sessionTtlHours()));
      case "webauthn-origin" ->
          current.withWebauthn(
              new WebauthnConfig(
                  webauthn.rpId(), webauthn.rpName(), List.of(value), webauthn.sessionTtlHours()));
      case "webauthn-session-ttl-hours" ->
          current.withWebauthn(
              new WebauthnConfig(
                  webauthn.rpId(),
                  webauthn.rpName(),
                  webauthn.origins(),
                  parseSessionTtlHours(value)));
      case "sync-role" ->
          HostSyncCommand.withBoxId(
              current.withSync(new SyncConfig(value, sync.main(), sync.handle(), sync.boxId())));
      case "sync-main" ->
          current.withSync(new SyncConfig(sync.role(), value, sync.handle(), sync.boxId()));
      case "sync-handle" ->
          current.withSync(new SyncConfig(sync.role(), sync.main(), value, sync.boxId()));
      case ListenConfig.API, ListenConfig.TERMINAL ->
          current.withListen(current.listen().with(key, value));
      case ComputerConfig.PER_PERSON_KEY ->
          current.withComputers(ComputerConfig.ofPerPerson(value));
      default -> throw new IllegalArgumentException("Unhandled key: " + key);
    };
  }

  /**
   * Parses and range-checks the session TTL, so both {@link #validate} and {@link #applyChange}
   * reject an out-of-range value with the same actionable message.
   */
  static int parseSessionTtlHours(String value) {
    int hours;
    try {
      hours = Integer.parseInt(value.strip());
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException(
          "Invalid session TTL: '" + value + "'. Expected a whole number of hours, e.g. 720.");
    }
    if (hours < WebauthnConfig.MIN_SESSION_TTL_HOURS
        || hours > WebauthnConfig.MAX_SESSION_TTL_HOURS) {
      throw new IllegalArgumentException(
          "Invalid session TTL: "
              + hours
              + " hours. Expected "
              + WebauthnConfig.MIN_SESSION_TTL_HOURS
              + " to "
              + WebauthnConfig.MAX_SESSION_TTL_HOURS
              + " (1 hour to 90 days).");
    }
    return hours;
  }
}
