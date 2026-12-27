/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.SubscriptionEnv;
import ai.singlr.sail.mainloop.CompanySocketClient;
import ai.singlr.sail.store.RunnerStore;
import java.io.BufferedWriter;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.io.Reader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeUnit;

/**
 * Production {@link LocalRunnerChatExecutor.ProcessLauncher} implementation for {@code
 * personal_mac} and {@code cloud_incus} runners, enforcing dev-user execution inside containers,
 * runner-token scrubbing, and kill-before-close process reaping.
 */
final class RunnerProcessLauncher {

  private static final long REAP_WAIT_MILLIS = 2000L;

  private RunnerProcessLauncher() {}

  static LocalRunnerChatExecutor.ProcessLauncher of(RunnerStore.Kind kind) {
    Objects.requireNonNull(kind, "kind");
    return spec -> {
      var command = kind == RunnerStore.Kind.CLOUD_INCUS ? incusExecCommand(spec) : spec.argv();
      var pb = new ProcessBuilder(command);
      pb.redirectError(ProcessBuilder.Redirect.DISCARD);
      if (kind == RunnerStore.Kind.PERSONAL_MAC && spec.workDir() != null) {
        pb.directory(spec.workDir().toFile());
      }
      var env = pb.environment();
      env.clear();
      env.putAll(spec.env());
      scrubRunnerCredentials(env);
      return new OsRunningProcess(pb.start());
    };
  }

  static List<String> incusExecCommand(LocalRunnerChatExecutor.LaunchSpec spec) {
    var instance = IncusRunnerCli.instanceName(spec.project(), spec.workspace());
    List<String> inner;
    if (spec.subscriptionMode()) {
      var cmd = new ArrayList<String>();
      cmd.add("env");
      for (var variable : SubscriptionEnv.variablesToScrub(spec.harness())) {
        cmd.add("-u");
        cmd.add(variable);
      }
      cmd.add("--");
      cmd.addAll(spec.argv());
      inner = cmd;
    } else {
      inner = spec.argv();
    }
    var containerEnv = new LinkedHashMap<String, String>();
    for (var key : List.of(CompanySocketClient.SOCKET_ENV, HarnessChat.DISABLE_CLAUDEAI_MCP_ENV)) {
      var val = spec.env().get(key);
      if (val != null && !val.isBlank()) {
        containerEnv.put(key, val);
      }
    }
    return ContainerExec.asDevUser(instance, ContainerExec.DEV_WORKSPACE, containerEnv, inner);
  }

  static void scrubRunnerCredentials(Map<String, String> env) {
    env.keySet()
        .removeIf(
            key -> {
              var upper = key.toUpperCase(Locale.ROOT);
              return "SAIL_RUNNER_TOKEN".equals(upper)
                  || (upper.startsWith("SAIL_")
                      && (upper.endsWith("_TOKEN") || upper.endsWith("_SECRET")));
            });
  }

  private static final class OsRunningProcess implements LocalRunnerChatExecutor.RunningProcess {
    private final Process process;
    private final Reader stdout;
    private final BufferedWriter stdin;

    private OsRunningProcess(Process process) {
      this.process = process;
      this.stdout = new InputStreamReader(process.getInputStream(), StandardCharsets.UTF_8);
      this.stdin =
          new BufferedWriter(
              new OutputStreamWriter(process.getOutputStream(), StandardCharsets.UTF_8));
    }

    @Override
    public Reader stdout() {
      return stdout;
    }

    @Override
    public BufferedWriter stdin() {
      return stdin;
    }

    @Override
    public boolean isAlive() {
      return process.isAlive();
    }

    @Override
    public void close() {
      process.descendants().forEach(ProcessHandle::destroyForcibly);
      process.destroyForcibly();
      try {
        process.waitFor(REAP_WAIT_MILLIS, TimeUnit.MILLISECONDS);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
      closeQuietly(process.getOutputStream());
      closeQuietly(stdout);
      closeQuietly(process.getInputStream());
      closeQuietly(process.getErrorStream());
    }

    private static void closeQuietly(AutoCloseable closeable) {
      try {
        closeable.close();
      } catch (Exception ignored) {
        var unused = ignored;
      }
    }
  }
}
