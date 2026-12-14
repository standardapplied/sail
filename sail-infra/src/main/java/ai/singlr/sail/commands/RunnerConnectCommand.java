/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerEndpoint;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import picocli.CommandLine.Command;
import picocli.CommandLine.Option;

/**
 * Connects this machine to a Sail control-plane server as an outbound WebSocket runner ({@code sail
 * runner connect}).
 */
@Command(
    name = "connect",
    description = "Connect this machine to a Sail server as a runner.",
    mixinStandardHelpOptions = true)
public final class RunnerConnectCommand implements Runnable {

  @Option(
      names = "--url",
      required = true,
      description = "Control-plane WebSocket URL (e.g. wss://sail.example.com/v1/runner/connect).")
  private String url;

  @Option(
      names = "--token-file",
      description = "Path to a file containing the enrolled runner bearer token.")
  private Path tokenFile;

  @Option(
      names = "--token",
      description =
          "Runner token. Insecure — visible in the process list and shell history; prefer"
              + " SAIL_RUNNER_TOKEN or --token-file.")
  private String token;

  @Option(
      names = "--kind",
      description = "Runner kind: personal_mac or cloud_incus.",
      defaultValue = "personal_mac")
  private String kind;

  @Option(names = "--dry-run", description = "Validate connection settings without connecting.")
  private boolean dryRun;

  @Option(names = "--json", description = "Emit connection summary as JSON.")
  private boolean json;

  @Override
  public void run() {
    CliCommand.run(json, this::execute);
  }

  private void execute() throws Exception {
    CliCommand.requireJsonOrDryRun(json, dryRun);
    var endpoint = RunnerEndpoint.normalize(url);
    var resolvedKind =
        RunnerStore.Kind.of(kind)
            .orElseThrow(
                () ->
                    new IllegalArgumentException(
                        "Invalid runner kind '"
                            + kind
                            + "': expected personal_mac or cloud_incus."));
    var resolvedToken = resolveToken();
    var os = detectOs();
    var arch = System.getProperty("os.arch", "");
    var config =
        new RunnerClient.Config(
            endpoint,
            resolvedToken,
            resolvedKind.wire(),
            os,
            arch,
            Map.of("protocol", 1),
            Duration.ofSeconds(1),
            Duration.ofSeconds(30));
    if (dryRun) {
      System.out.println(
          "Would connect "
              + resolvedKind.wire()
              + " runner ("
              + os
              + "/"
              + arch
              + ") to "
              + endpoint);
      return;
    }
    if (json) {
      var summary = new LinkedHashMap<String, Object>();
      summary.put("endpoint", endpoint.toString());
      summary.put("kind", resolvedKind.wire());
      summary.put("os", os);
      summary.put("arch", arch);
      System.out.println(YamlUtil.dumpJson(summary));
    }
    try (var client =
        new RunnerClient(config, RunnerConnectCommand::handleRpc, frame -> {}, () -> 0)) {
      Runtime.getRuntime()
          .addShutdownHook(new Thread(client::close, "sail-runner-connect-shutdown"));
      client.runLoop();
    }
  }

  private String resolveToken() throws IOException {
    if (tokenFile != null) {
      if (!Files.isRegularFile(tokenFile)) {
        throw new IllegalArgumentException("Runner token file not found: " + tokenFile);
      }
      var raw = Files.readString(tokenFile, StandardCharsets.UTF_8).strip();
      if (raw.isEmpty()) {
        throw new IllegalArgumentException("Runner token file is empty: " + tokenFile);
      }
      return raw;
    }
    if (Strings.isNotBlank(token)) {
      return token.strip();
    }
    var env = System.getenv("SAIL_RUNNER_TOKEN");
    if (Strings.isNotBlank(env)) {
      return env.strip();
    }
    throw new IllegalArgumentException(
        "A runner token is required: pass --token-file, --token, or set SAIL_RUNNER_TOKEN.");
  }

  private static String detectOs() {
    var name = System.getProperty("os.name", "").toLowerCase(Locale.ROOT);
    if (name.contains("mac") || name.contains("darwin")) {
      return "darwin";
    }
    if (name.contains("linux")) {
      return "linux";
    }
    return name;
  }

  private static Map<String, Object> handleRpc(String method, Map<String, Object> params) {
    if ("runner.ping".equals(method)) {
      return Map.of("ok", true);
    }
    throw new UnsupportedOperationException("Unsupported runner RPC method: " + method);
  }
}
