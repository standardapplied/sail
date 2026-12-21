/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.runner.CloudIncusComputerExecutor;
import ai.singlr.sail.runner.LocalRunnerChatExecutor;
import ai.singlr.sail.runner.PersonalMacComputerExecutor;
import ai.singlr.sail.runner.RunnerCapabilities;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerComputerExecutor;
import ai.singlr.sail.runner.RunnerEndpoint;
import ai.singlr.sail.runner.RunnerWorker;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Locale;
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

  private static final int MAX_COMPUTERS_LIMIT = 1024;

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

  @Option(
      names = "--pool",
      description = "ZFS storage pool name for cloud_incus runners (auto-detected when omitted).")
  private String pool;

  @Option(
      names = "--work-root",
      description =
          "Isolated workspace root directory for personal_mac runners (default:"
              + " ~/sail-workspaces).")
  private Path workRoot;

  @Option(
      names = "--max-computers",
      description = "Optional worker-side computer capacity reported in runner capabilities.")
  private Integer maxComputers;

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
    var validatedPool = RunnerCapabilities.validateOptionalPool(pool);
    validateMaxComputers(maxComputers);
    var resolvedToken = resolveToken();
    var resolvedWorkRoot =
        workRoot != null ? workRoot : PersonalMacComputerExecutor.defaultWorkRoot();
    var os = detectOs();
    var arch = System.getProperty("os.arch", "");
    var shell = new ShellExecutor(dryRun);
    var capabilities = RunnerCapabilities.probe(resolvedKind, validatedPool, maxComputers, shell);
    var config =
        new RunnerClient.Config(
            endpoint,
            resolvedToken,
            resolvedKind.wire(),
            os,
            arch,
            capabilities,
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
      summary.put("capabilities", capabilities);
      System.out.println(YamlUtil.dumpJson(summary));
    }
    var detectedPool =
        validatedPool != null
            ? validatedPool
            : (capabilities.get("zfs_pool") instanceof String value ? value : null);
    CloudIncusComputerExecutor cloudIncus = null;
    RunnerComputerExecutor computers;
    if (resolvedKind == RunnerStore.Kind.CLOUD_INCUS) {
      cloudIncus = new CloudIncusComputerExecutor(shell, detectedPool);
      cloudIncus.syncActiveFromIncus();
      computers = cloudIncus;
    } else {
      computers = new PersonalMacComputerExecutor(resolvedWorkRoot);
    }
    var chats = new LocalRunnerChatExecutor(resolvedKind, computers::workspaceDirectory);
    chats.setMcpConfigProvider(computers::mcpConfigPath);
    var portalBridge = new ai.singlr.sail.runner.RemotePortalBridge(resolvedKind);
    var fileBridge =
        new ai.singlr.sail.runner.RemoteFileStreamBridge(resolvedKind, computers, shell);
    try (var worker = new RunnerWorker(computers, chats, capabilities);
        var client =
            new RunnerClient(
                config,
                (method, params) -> {
                  try {
                    return worker.handle(method, params);
                  } finally {
                    if (method != null && method.startsWith("computer.") && params != null) {
                      var proj = params.get("project") instanceof String s ? s : null;
                      var ws = params.get("workspace") instanceof String s ? s : null;
                      portalBridge.evict(proj, ws);
                    }
                  }
                },
                worker::onStreamFrame,
                worker::activeComputers)) {
      worker.setTurnEventSink(client::sendTurnEvent);
      worker.setActiveComputersListener(client::sendHeartbeat);
      var companyRoot =
          resolvedKind == RunnerStore.Kind.CLOUD_INCUS
              ? Path.of(System.getProperty("user.home", "."), ".sail", "runner-co")
              : resolvedWorkRoot.resolve(".sail-co");
      var locksDir = Path.of(System.getProperty("user.home", "."), ".sail", "runner-locks");
      var companyProxy =
          new ai.singlr.sail.runner.RemoteCompanySocketProxy(
              resolvedKind, shell, locksDir, companyRoot, client::call);
      worker.setCompanySocketProxy(companyProxy);
      chats.setCompanySocketPathProvider(companyProxy::socketPathFor);
      worker.setDocsAndCheckpoints(
          new ai.singlr.sail.runner.RemoteDocsAndCheckpoints(
              resolvedKind, computers, shell, locksDir));
      var ptyDir =
          resolvedKind == RunnerStore.Kind.CLOUD_INCUS
              ? Path.of(System.getProperty("user.home", "."), ".sail", "runner-pty")
              : resolvedWorkRoot.resolve(".sail-pty");
      var ptyHost =
          new ai.singlr.sail.runner.RunnerPtyHost(resolvedKind, computers, ptyDir, client::call);
      worker.setPtyHost(ptyHost);
      var resetMux =
          (Runnable)
              () ->
                  worker.setStreamMux(
                      new ai.singlr.sail.runner.RunnerStreamMux(
                          false,
                          client::sendBinary,
                          (header, stream) -> {
                            var streamKind = header.get("kind") instanceof String s ? s : "";
                            if ("portal".equals(streamKind)) {
                              portalBridge.openPortal(header, stream);
                            } else if ("pty".equals(streamKind)) {
                              ptyHost.openStream(header, stream);
                            } else if ("file".equals(streamKind)) {
                              fileBridge.openFile(header, stream);
                            } else {
                              throw new IllegalArgumentException(
                                  "Unsupported runner stream kind: " + streamKind);
                            }
                          }));
      resetMux.run();
      client.setOnDisconnect(resetMux);
      if (cloudIncus != null) {
        var syncTarget = cloudIncus;
        client.setOnConnect(
            () -> {
              syncTarget.syncActiveFromIncus();
              client.sendHeartbeat();
            });
      }
      var shutdownHook =
          new Thread(
              () -> {
                client.close();
                worker.close();
              },
              "sail-runner-connect-shutdown");
      Runtime.getRuntime().addShutdownHook(shutdownHook);
      try {
        client.runLoop();
      } finally {
        try {
          Runtime.getRuntime().removeShutdownHook(shutdownHook);
        } catch (IllegalStateException ignored) {
          var unused = ignored;
        }
      }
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

  private static void validateMaxComputers(Integer value) {
    if (value != null && (value < 1 || value > MAX_COMPUTERS_LIMIT)) {
      throw new IllegalArgumentException(
          "--max-computers must be between 1 and " + MAX_COMPUTERS_LIMIT + ".");
    }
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
}
