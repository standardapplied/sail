/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ApnsConfig;
import ai.singlr.sail.config.ComputerConfig;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.config.TrustedProxies;
import ai.singlr.sail.config.WebauthnConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxIdentity;
import ai.singlr.sail.engine.ContainerAuthorizedKeys;
import ai.singlr.sail.engine.NetworkDetector;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.WorkstationIdentity;
import ai.singlr.sail.ssh.SshPublicKey;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.util.LinkedHashMap;
import java.util.List;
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
          "handle",
          "webauthn-rp-id",
          "webauthn-rp-name",
          "webauthn-origin",
          "webauthn-session-ttl-hours",
          "webauthn-apple-app-id",
          "trusted-proxies",
          "apns-key-id",
          "apns-team-id",
          "apns-key-path",
          "apns-topic",
          ListenConfig.API,
          ListenConfig.TERMINAL,
          ComputerConfig.PER_PERSON_KEY,
          "portal-domain");
  private static final Set<String> RESTART_API_KEYS =
      Set.of(
          "webauthn-rp-id",
          "webauthn-rp-name",
          "webauthn-origin",
          "webauthn-session-ttl-hours",
          "webauthn-apple-app-id",
          "trusted-proxies",
          "apns-key-id",
          "apns-team-id",
          "apns-key-path",
          "apns-topic",
          ListenConfig.API,
          ComputerConfig.PER_PERSON_KEY,
          "portal-domain");
  private static final Pattern RP_ID = Pattern.compile("[a-z0-9]([a-z0-9.-]*[a-z0-9])?");
  private static final Pattern ORIGIN = Pattern.compile("https?://\\S+[^/]");

  @Parameters(index = "0", description = "Configuration key (e.g. 'server-ip', 'webauthn-rp-id').")
  private String key;

  @Parameters(
      index = "1",
      arity = "0..1",
      description =
          "Value to set. Omit for ssh-public-key to auto-detect it from your authorized_keys.")
  private String value;

  @Option(names = "--dry-run", description = "Print what would change without writing.")
  private boolean dryRun;

  @Option(names = "--json", description = "Output in JSON format.")
  private boolean json;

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

    YamlUtil.dumpToFile(updated.toMap(), hostYamlPath);

    if (json) {
      var map = new LinkedHashMap<String, Object>();
      map.put("key", key);
      map.put("value", value);
      map.put("status", "updated");
      System.out.println(YamlUtil.dumpJson(map));
      return;
    }

    System.out.println(Ansi.AUTO.string("  @|bold,green ✓|@ " + key + " = " + value));
    if (RESTART_API_KEYS.contains(key)) {
      System.out.println(
          Ansi.AUTO.string("  @|faint Restart to apply: sudo systemctl restart sail-api|@"));
    }
    if (ListenConfig.TERMINAL.equals(key)) {
      System.out.println(
          Ansi.AUTO.string(
              "  @|faint Restart to apply: sudo systemctl restart sail-api sail-pty-host|@"));
    }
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
    writeKey(dest, chosen);
    List<String> unreached;
    try {
      unreached =
          ContainerAuthorizedKeys.rekeyWorkstation(
              new ShellExecutor(false),
              SailPaths.controlPlaneDb(),
              BoxIdentity.handle(),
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

  private static Path authorizedKeysPath() {
    return SailPaths.invokingHome().resolve(".ssh").resolve("authorized_keys");
  }

  static SshPublicKey writeWorkstationKey(Path dest, String value) throws IOException {
    return writeKey(dest, SshPublicKey.parse(value));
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
      case "webauthn-apple-app-id" -> parseAppleAppIds(value);
      case "trusted-proxies" -> TrustedProxies.parseCsv(value);
      case "apns-key-id" -> {
        if (!ListenConfig.NONE.equals(value)) {
          ApnsConfig.requireValidAppleId(value, "APNs key ID");
        }
      }
      case "apns-team-id" -> {
        if (!ListenConfig.NONE.equals(value)) {
          ApnsConfig.requireValidAppleId(value, "APNs team ID");
        }
      }
      case "apns-key-path" -> {
        if (!ListenConfig.NONE.equals(value)) {
          var keyPath = java.nio.file.Path.of(value);
          if (!java.nio.file.Files.isRegularFile(keyPath)
              || !java.nio.file.Files.isReadable(keyPath)) {
            throw new IllegalArgumentException(
                "APNs key path must point to a readable .p8 file (or 'none'): " + value);
          }
        }
      }
      case "apns-topic" -> {
        if (!ListenConfig.NONE.equals(value)) {
          ApnsConfig.requireValidTopic(value);
        }
      }
      case ListenConfig.API, ListenConfig.TERMINAL -> ListenConfig.none().with(key, value);
      case ComputerConfig.PER_PERSON_KEY -> ComputerConfig.ofPerPerson(value);
      case "portal-domain" -> {
        if (!ListenConfig.NONE.equals(value)
            && ai.singlr.sail.api.PortalSubdomain.normalizeDomain(value) == null) {
          throw new IllegalArgumentException(
              "Invalid portal-domain: '"
                  + value
                  + "'. Expected a lowercase DNS domain (e.g. portals.example.com) or 'none'.");
        }
      }
      default -> {}
    }
  }

  static HostYaml applyChange(HostYaml current, String key, String value) {
    var webauthn = current.webauthn();
    return switch (key) {
      case "server-ip" -> current.withServerIp(value);
      case "handle" -> current.withHandle(value);
      case "webauthn-rp-id" ->
          current.withWebauthn(
              new WebauthnConfig(
                  value,
                  webauthn.rpName(),
                  webauthn.origins(),
                  webauthn.sessionTtlHours(),
                  webauthn.appleAppIds()));
      case "webauthn-rp-name" ->
          current.withWebauthn(
              new WebauthnConfig(
                  webauthn.rpId(),
                  value,
                  webauthn.origins(),
                  webauthn.sessionTtlHours(),
                  webauthn.appleAppIds()));
      case "webauthn-origin" ->
          current.withWebauthn(
              new WebauthnConfig(
                  webauthn.rpId(),
                  webauthn.rpName(),
                  List.of(value),
                  webauthn.sessionTtlHours(),
                  webauthn.appleAppIds()));
      case "webauthn-session-ttl-hours" ->
          current.withWebauthn(
              new WebauthnConfig(
                  webauthn.rpId(),
                  webauthn.rpName(),
                  webauthn.origins(),
                  parseSessionTtlHours(value),
                  webauthn.appleAppIds()));
      case "webauthn-apple-app-id" ->
          current.withWebauthn(
              new WebauthnConfig(
                  webauthn.rpId(),
                  webauthn.rpName(),
                  webauthn.origins(),
                  webauthn.sessionTtlHours(),
                  parseAppleAppIds(value)));
      case "trusted-proxies" -> current.withTrustedProxies(TrustedProxies.parseCsv(value));
      case "apns-key-id", "apns-team-id", "apns-key-path", "apns-topic" ->
          applyApnsChange(current, key, value);
      case ListenConfig.API, ListenConfig.TERMINAL ->
          current.withListen(current.listen().with(key, value));
      case ComputerConfig.PER_PERSON_KEY ->
          current.withComputers(ComputerConfig.ofPerPerson(value));
      case "portal-domain" ->
          current.withPortalDomain(ListenConfig.NONE.equals(value) ? null : value);
      default -> throw new IllegalArgumentException("Unhandled key: " + key);
    };
  }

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

  static List<String> parseAppleAppIds(String value) {
    if (ListenConfig.NONE.equals(value.strip())) {
      return List.of();
    }
    var ids =
        java.util.Arrays.stream(value.split(","))
            .map(String::strip)
            .filter(s -> !s.isEmpty())
            .toList();
    if (ids.isEmpty()) {
      throw new IllegalArgumentException(
          "Invalid Apple App ID list: '"
              + value
              + "'. Expected TEAMID.bundle.id (comma-separated) or 'none'.");
    }
    for (var id : ids) {
      WebauthnConfig.requireValidAppleAppId(id);
    }
    return ids;
  }

  private static HostYaml applyApnsChange(HostYaml current, String key, String value) {
    var apns = current.apns();
    var next = ListenConfig.NONE.equals(value) ? null : value.strip();
    return current.withApns(
        switch (key) {
          case "apns-key-id" -> new ApnsConfig(next, apns.teamId(), apns.keyPath(), apns.topic());
          case "apns-team-id" -> new ApnsConfig(apns.keyId(), next, apns.keyPath(), apns.topic());
          case "apns-key-path" -> new ApnsConfig(apns.keyId(), apns.teamId(), next, apns.topic());
          case "apns-topic" -> new ApnsConfig(apns.keyId(), apns.teamId(), apns.keyPath(), next);
          default -> apns;
        });
  }
}
