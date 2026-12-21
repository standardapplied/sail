/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.PortalPorts;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.WorkspaceParsers;
import java.io.IOException;
import java.time.Duration;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.TimeoutException;

/**
 * Discovers listening TCP dev-server ports on a {@code personal_mac} (or local) runner host using
 * {@code lsof -nP -iTCP -sTCP:LISTEN} on macOS and {@code ss -ltnpH} on Linux.
 */
public final class LocalListeningPorts {

  private static final Duration TIMEOUT = Duration.ofSeconds(5);

  private LocalListeningPorts() {}

  static List<DocumentBackend.ListeningPort> list(ShellExec shell)
      throws IOException, InterruptedException, TimeoutException {
    if (shell == null) {
      return List.of();
    }
    var os = System.getProperty("os.name", "").toLowerCase(Locale.ROOT);
    return listForOs(shell, os);
  }

  static List<DocumentBackend.ListeningPort> listForOs(ShellExec shell, String lowerOsName)
      throws IOException, InterruptedException, TimeoutException {
    if (lowerOsName.contains("mac")) {
      var res = shell.exec(List.of("lsof", "-nP", "-iTCP", "-sTCP:LISTEN"), null, TIMEOUT);
      return res.ok() ? parseLsofListeningPorts(res.stdout()) : List.of();
    }
    try {
      var res = shell.exec(List.of("ss", "-ltnpH"), null, TIMEOUT);
      if (res.ok()) {
        return WorkspaceParsers.parseListeningPorts(res.stdout());
      }
    } catch (IOException ignored) {
      // fall through to lsof when ss is unavailable
    }
    var lsof = shell.exec(List.of("lsof", "-nP", "-iTCP", "-sTCP:LISTEN"), null, TIMEOUT);
    return lsof.ok() ? parseLsofListeningPorts(lsof.stdout()) : List.of();
  }

  /**
   * Parses {@code lsof -nP -iTCP -sTCP:LISTEN} output (macOS and Linux) into sorted, deduplicated
   * allowed portal ports.
   */
  public static List<DocumentBackend.ListeningPort> parseLsofListeningPorts(String stdout) {
    if (Strings.isBlank(stdout)) {
      return List.of();
    }
    Map<Integer, String> found = new TreeMap<>();
    for (var rawLine : stdout.split("\n")) {
      var line = rawLine.strip();
      if (line.isEmpty() || line.startsWith("COMMAND ")) {
        continue;
      }
      var tokens = line.split("\\s+");
      if (tokens.length < 10 || !"(LISTEN)".equals(tokens[tokens.length - 1])) {
        continue;
      }
      var process = tokens[0];
      var nameToken = tokens[tokens.length - 2];
      var port = parsePort(nameToken);
      if (port < 0 || !PortalPorts.isAutoDetected(port)) {
        continue;
      }
      found.merge(port, process == null ? "" : process, (a, b) -> a.isEmpty() ? b : a);
    }
    return found.entrySet().stream()
        .map(
            entry ->
                new DocumentBackend.ListeningPort(
                    entry.getKey(), entry.getValue().isEmpty() ? null : entry.getValue()))
        .toList();
  }

  private static int parsePort(String address) {
    var colon = address.lastIndexOf(':');
    if (colon < 0 || colon == address.length() - 1) {
      return -1;
    }
    try {
      return Integer.parseInt(address.substring(colon + 1));
    } catch (NumberFormatException e) {
      return -1;
    }
  }
}
