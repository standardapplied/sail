/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ProjectDefinition;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeoutException;

/**
 * Installs a project definition's runtimes inside a container, in declared order: Ubuntu packages
 * via {@code dpkg -s} and {@code apt-get install}, and scripted runtimes via an optional
 * login-shell {@code check} and a temporary root script pushed byte-identically with {@code
 * RUNTIME} and {@code VERSION} in its environment.
 */
final class RuntimeInstaller {

  static final int MAX_FAILURE_LINES = 20;
  static final int MAX_FAILURE_CHARS = 4096;

  /** What {@code dpkg -s} says of a package that is installed, not one removed with its config. */
  private static final String DPKG_INSTALLED = "Status: install ok installed";

  private final ShellExec shell;
  private final Duration timeout;

  RuntimeInstaller(ShellExec shell, Duration timeout) {
    this.shell = Objects.requireNonNull(shell, "shell");
    this.timeout = Objects.requireNonNull(timeout, "timeout");
  }

  /**
   * Installs each runtime in {@code runtimes} in iteration order and returns a summary naming each
   * runtime and whether it was installed or already present.
   */
  String installAll(String containerName, Map<String, ProjectDefinition.Runtime> runtimes)
      throws IOException, InterruptedException, TimeoutException {
    var results = new ArrayList<String>(runtimes.size());
    for (var entry : runtimes.entrySet()) {
      var runtimeName = entry.getKey();
      var runtime = entry.getValue();
      var installed =
          runtime.isApt()
              ? installApt(containerName, runtimeName, runtime.apt())
              : installScript(containerName, runtimeName, runtime);
      results.add(runtimeName + (installed ? " (installed)" : " (already installed)"));
    }
    return "Runtimes: " + String.join(", ", results);
  }

  private boolean installApt(String containerName, String runtimeName, String pkg)
      throws IOException, InterruptedException, TimeoutException {
    var check = shell.exec(ContainerExec.asRoot(containerName, List.of("dpkg", "-s", pkg)));
    if (check.ok() && check.stdout().contains(DPKG_INSTALLED)) {
      return false;
    }
    var result =
        shell.exec(
            ContainerExec.asRoot(
                containerName,
                Map.of("DEBIAN_FRONTEND", "noninteractive"),
                List.of("apt-get", "install", "-y", "-qq", "--", pkg)),
            null,
            timeout);
    if (!result.ok()) {
      throw failed(
          runtimeName,
          "Failed to install runtime '"
              + runtimeName
              + "' (apt package '"
              + pkg
              + "'): "
              + tail(result.reason()));
    }
    return true;
  }

  private boolean installScript(
      String containerName, String runtimeName, ProjectDefinition.Runtime runtime)
      throws IOException, InterruptedException, TimeoutException {
    var env = new LinkedHashMap<String, String>();
    env.put("RUNTIME", runtimeName);
    env.put("VERSION", Objects.requireNonNullElse(runtime.version(), ""));
    if (runtime.check() != null) {
      var check =
          shell.exec(
              ContainerExec.asDevUser(
                  containerName, null, env, List.of("bash", "-lc", runtime.check())));
      if (check.ok()
          && (runtime.version() == null
              || matchesVersion(check.stdout() + "\n" + check.stderr(), runtime.version()))) {
        return false;
      }
    }
    var mktemp =
        shell.exec(
            ContainerExec.asRoot(containerName, List.of("mktemp", "/tmp/sail-runtime.XXXXXX")));
    if (!mktemp.ok()) {
      throw new IOException(
          "Failed to create temp file for runtime '" + runtimeName + "': " + mktemp.reason());
    }
    var tmpPath = mktemp.stdout().strip();
    if (tmpPath.isEmpty()) {
      if (!shell.isDryRun()) {
        throw new IOException(
            "Failed to create temp file for runtime '"
                + runtimeName
                + "': mktemp returned no path.");
      }
      tmpPath = "/tmp/sail-runtime.dryrun";
    }
    try {
      ContainerFilePush.push(
          shell, containerName, tmpPath, runtime.install(), List.of("--mode", "0700"));
      var result =
          shell.exec(
              ContainerExec.asRoot(
                  containerName, env, List.of("bash", "-euo", "pipefail", tmpPath)),
              null,
              timeout);
      if (!result.ok()) {
        throw scriptFailed(runtimeName, result);
      }
      return true;
    } finally {
      shell.exec(ContainerExec.asRoot(containerName, List.of("rm", "-f", "--", tmpPath)));
    }
  }

  /**
   * Whether {@code output} names {@code version} by whole components: not immediately preceded by
   * an ASCII digit or a dot, and not immediately followed by an ASCII digit.
   */
  static boolean matchesVersion(String output, String version) {
    if (output == null || version == null || version.isEmpty()) {
      return false;
    }
    var from = 0;
    while (from <= output.length() - version.length()) {
      var idx = output.indexOf(version, from);
      if (idx < 0) {
        return false;
      }
      var end = idx + version.length();
      if (validPrefix(output, idx) && validSuffix(output, end)) {
        return true;
      }
      from = idx + 1;
    }
    return false;
  }

  private static boolean validPrefix(String text, int start) {
    if (start == 0) {
      return true;
    }
    var before = text.charAt(start - 1);
    return !isAsciiDigit(before) && before != '.';
  }

  private static boolean validSuffix(String text, int end) {
    return end >= text.length() || !isAsciiDigit(text.charAt(end));
  }

  private static boolean isAsciiDigit(char c) {
    return c >= '0' && c <= '9';
  }

  private static IllegalStateException scriptFailed(String runtimeName, ShellExec.Result result) {
    var source = Strings.isBlank(result.stderr()) ? result.stdout() : result.stderr();
    var tail = tail(source);
    var header = "Failed to install runtime '" + runtimeName + "' (exit " + result.exitCode() + ")";
    return failed(runtimeName, tail.isEmpty() ? header + "." : header + ":\n" + tail);
  }

  /**
   * A runtime's failed install in a person's words ({@link Remedied}), so a template build's record
   * and the API say which runtime failed and what its installer last said, not that a tool failed.
   */
  private static IllegalStateException failed(String runtimeName, String reason) {
    return Remedied.state(
        reason,
        Remedy.of(
            "Correct runtimes." + runtimeName + " in the project's definition, then build again."));
  }

  /** At most the last {@link #MAX_FAILURE_LINES} lines of {@code text}, bounded in characters. */
  static String tail(String text) {
    if (text == null || text.isBlank()) {
      return "";
    }
    var lines = text.stripTrailing().lines().toList();
    var kept =
        lines.size() <= MAX_FAILURE_LINES
            ? lines
            : lines.subList(lines.size() - MAX_FAILURE_LINES, lines.size());
    var joined = String.join("\n", kept);
    if (joined.length() > MAX_FAILURE_CHARS) {
      return joined.substring(joined.length() - MAX_FAILURE_CHARS);
    }
    return joined;
  }
}
