/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.commands.RunnerConnectCommand;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.RunnerStore;
import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

class RunnerCapabilitiesAndExecutorsTest {

  @TempDir Path tempDir;

  @Test
  void capabilitiesProbeReadsLinuxMeminfoZfsPoolAndYamlHarnessNames() throws Exception {
    var meminfo = tempDir.resolve("meminfo");
    Files.writeString(meminfo, "MemTotal:       33554432 kB\nMemFree:        1000 kB\n");

    var binDir = tempDir.resolve("bin");
    Files.createDirectories(binDir);
    var claudeBin = binDir.resolve("claude");
    Files.writeString(claudeBin, "#!/bin/sh\n");
    Files.setPosixFilePermissions(claudeBin, PosixFilePermissions.fromString("rwxr-xr-x"));

    ShellExec fakeShell =
        shellOf(
            cmd ->
                cmd.equals(List.of("incus", "storage", "list", "--format", "json"))
                    ? new ShellExec.Result(0, "[{\"name\":\"fast-zfs\",\"driver\":\"zfs\"}]", "")
                    : new ShellExec.Result(1, "", "unsupported"));

    var caps =
        RunnerCapabilities.probe(
            RunnerStore.Kind.CLOUD_INCUS,
            null,
            12,
            fakeShell,
            8,
            meminfo,
            "Linux",
            binDir.toString());
    assertEquals(1, caps.get("protocol"));
    assertEquals(8, caps.get("cpu_cores"));
    assertEquals(32768L, caps.get("memory_mb"));
    assertEquals(true, caps.get("incus"));
    assertEquals("fast-zfs", caps.get("zfs_pool"));
    assertEquals(List.of("claude-code"), caps.get("harnesses"));
    assertEquals(12, caps.get("max_computers"));

    var explicit =
        RunnerCapabilities.probe(
            RunnerStore.Kind.CLOUD_INCUS,
            "custom-pool",
            null,
            shellOf(cmd -> new ShellExec.Result(1, "", "incus missing")),
            4,
            tempDir.resolve("missing"),
            "Linux",
            "");
    assertEquals(false, explicit.get("incus"));
    assertEquals("custom-pool", explicit.get("zfs_pool"));
    assertEquals(0L, explicit.get("memory_mb"));
    assertEquals(List.of(), explicit.get("harnesses"));

    var macCaps =
        RunnerCapabilities.probe(
            RunnerStore.Kind.PERSONAL_MAC,
            null,
            4,
            shellOf(
                cmd ->
                    cmd.equals(List.of("sysctl", "-n", "hw.memsize"))
                        ? new ShellExec.Result(0, "17179869184\n", "")
                        : new ShellExec.Result(1, "", "")),
            10,
            null,
            "Mac OS X",
            binDir + File.pathSeparator + "/nonexistent");
    assertEquals(16384L, macCaps.get("memory_mb"));
    assertEquals(false, macCaps.get("incus"));
    assertFalse(macCaps.containsKey("zfs_pool"));
    assertEquals(List.of("claude-code"), macCaps.get("harnesses"));

    assertThrows(
        IllegalArgumentException.class, () -> RunnerCapabilities.validateOptionalPool("../escape"));
    assertThrows(
        IllegalArgumentException.class, () -> RunnerCapabilities.validateOptionalPool("-bad-flag"));
  }

  @Test
  void cloudIncusExecutorEnforcesThreadOwnershipCleanupHoldingsAndValidation() throws Exception {
    var incus = new FakeIncusShell();
    incus.addInstance(
        "acme--tmpl", "Stopped", "zfs-pool", Map.of("user.sail.template.current", "v3"));

    var executor = new CloudIncusComputerExecutor(incus, "zfs-pool", tempDir.resolve("locks"));
    var longTitle = "t".repeat(400);
    var brought =
        executor.bringUp(
            "acme", "feat-1", "thr-1", longTitle, false, Map.of("cpu", "2", "memory", "4GiB"));
    assertEquals("running", brought.get("state"));
    assertEquals("v3", brought.get("template_version"));
    assertEquals(1, executor.activeComputers());
    assertEquals(
        256, incus.instances.get("acme-feat-1").config.get(BoxInstances.TITLE_KEY).length());

    assertThrows(
        IllegalStateException.class,
        () -> executor.stop("acme", "feat-1", "other-thread"),
        "wrong thread_id is rejected");
    assertThrows(
        IllegalStateException.class,
        () -> executor.stop("acme", "feat-1", null),
        "omitted thread_id is rejected on thread-owned container");
    assertThrows(
        IllegalStateException.class,
        () -> executor.stop("acme", "feat-1", ""),
        "blank thread_id is rejected on thread-owned container");
    assertThrows(
        IllegalStateException.class,
        () -> executor.delete("acme", "feat-1", "other-thread"),
        "wrong thread_id cannot delete");
    assertThrows(
        IllegalStateException.class,
        () -> executor.delete("acme", "feat-1", ""),
        "blank thread_id cannot delete thread-owned container");

    incus.runningOperations.add("/1.0/instances/acme-feat-1");
    assertEquals(false, executor.rest("acme", "feat-1", "thr-1").get("stopped"));
    assertThrows(
        IllegalStateException.class,
        () -> executor.retire("acme", "feat-1", "thr-1"),
        "attended container is refused by retire");

    incus.runningOperations.clear();
    var retired = executor.retire("acme", "feat-1", "thr-1");
    assertEquals(
        "UNREAD", retired.get("kept_why"), "fail-closed holdings keeps container on retire");
    assertEquals(0, executor.activeComputers());
    assertEquals(true, executor.inspect("acme", "feat-1").get("exists"));

    assertTrue(executor.holdings("acme", "feat-1", "thr-1").containsKey("unreadable"));

    incus.instances.get("acme-feat-1").config.remove(BoxInstances.READY_KEY);
    executor.bringUp("acme", "feat-1", "thr-1", "Reconfigured", false, Map.of());
    assertEquals(
        "true",
        incus.instances.get("acme-feat-1").config.get(BoxInstances.READY_KEY),
        "container missing ready key is reconfigured");

    incus.failGracefulStop = true;
    executor.stop("acme", "feat-1", "thr-1");
    assertTrue(incus.commands.contains(List.of("incus", "stop", "--force", "acme-feat-1")));
    executor.delete("acme", "feat-1", "thr-1");
    assertEquals(false, executor.inspect("acme", "feat-1").get("exists"));

    incus.failConfig = true;
    assertThrows(
        IOException.class,
        () -> executor.bringUp("acme", "half-built", "thr-2", "", false, Map.of()));
    assertFalse(
        incus.instances.containsKey("acme-half-built"),
        "half-configured container is cleaned up on configure failure");
    incus.failConfig = false;

    assertThrows(
        IllegalArgumentException.class,
        () -> executor.bringUp("../evil", "ws", "t", "", false, Map.of()));
    assertThrows(
        IllegalArgumentException.class,
        () -> executor.bringUp("acme", "ws", "t", "", false, Map.of("cpu", "1;rm -rf /")));
    assertThrows(
        IllegalArgumentException.class,
        () -> executor.bringUp("acme", "ws", "t", "", false, Map.of("memory", "bad")));
  }

  @Test
  void personalMacExecutorIsolatesWorkspacesRejectsFilesSymlinksAndFailsClosedOnRetire()
      throws Exception {
    var workRoot = tempDir.resolve("mac-workspaces");
    var executor = new PersonalMacComputerExecutor(workRoot);

    var brought = executor.bringUp("acme", "ws-1", "thr-1", "Mac WS", false, Map.of());
    assertEquals(true, brought.get("running"));
    assertEquals(1, executor.activeComputers());

    var wsPath = Path.of((String) brought.get("path"));
    var userFile = wsPath.resolve("notes.txt");
    Files.writeString(userFile, "keep me");

    // Initialize a git repo with untracked work so retire fails closed with UNSAVED
    var init = new ProcessBuilder("git", "-C", wsPath.toString(), "init").start();
    assertEquals(0, init.waitFor());

    var retired = executor.retire("acme", "ws-1", "thr-1");
    assertEquals("UNSAVED", retired.get("kept_why"));
    assertEquals(0, executor.activeComputers());
    assertTrue(Files.exists(userFile), "retire fails closed and preserves user files");

    // A clean workspace with no unsaved git work retires and deletes cleanly
    var cleanBrought =
        executor.bringUp("acme", "ws-clean", "thr-clean", "Clean WS", false, Map.of());
    var cleanPath = Path.of((String) cleanBrought.get("path"));
    assertEquals(Map.of(), executor.retire("acme", "ws-clean", "thr-clean"));
    assertFalse(Files.exists(cleanPath), "clean workspace is deleted on retire");

    var outsideDir = tempDir.resolve("outside-secret");
    Files.createDirectories(outsideDir);
    var outsideFile = outsideDir.resolve("precious.txt");
    Files.writeString(outsideFile, "never delete");
    Files.createSymbolicLink(wsPath.resolve("escape-link"), outsideDir);

    executor.delete("acme", "ws-1", "thr-1");
    assertFalse(Files.exists(wsPath));
    assertTrue(Files.exists(outsideFile), "delete never follows symlinks outside work-root");

    Files.writeString(workRoot.resolve("file-project"), "not a dir");
    assertThrows(
        SecurityException.class,
        () -> executor.bringUp("file-project", "ws-1", "thr-2", "", false, Map.of()));

    Files.createDirectories(workRoot.resolve("acme"));
    Files.writeString(workRoot.resolve("acme").resolve("file-ws"), "not a dir");
    assertThrows(
        SecurityException.class,
        () -> executor.bringUp("acme", "file-ws", "thr-2", "", false, Map.of()));

    Files.createSymbolicLink(workRoot.resolve("acme").resolve("linked-ws"), outsideDir);
    assertThrows(
        SecurityException.class,
        () -> executor.bringUp("acme", "linked-ws", "thr-2", "", false, Map.of()));
    assertThrows(
        IllegalArgumentException.class,
        () -> executor.bringUp("acme", "../outside", "thr-3", "", false, Map.of()));
  }

  @Test
  void replyParserIncusExecScrubbingAndConnectCommandValidateProperly() throws Exception {
    var allow =
        RunnerReplyParser.parse(
            ChatWire.replyFields(new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));
    assertEquals(ChatWire.Decision.ALLOW, allow.decision());

    var denyLiteralNull =
        RunnerReplyParser.parse(
            ChatWire.replyFields(new ChatWire.Reply(ChatWire.Decision.DENY, "null", List.of())));
    assertEquals(ChatWire.Decision.DENY, denyLiteralNull.decision());
    assertEquals("null", denyLiteralNull.message(), "literal string 'null' is preserved");

    var structuredAnswer =
        RunnerReplyParser.parse(
            ChatWire.replyFields(
                new ChatWire.Reply(
                    ChatWire.Decision.ANSWER,
                    null,
                    List.of(new ChatWire.Answer("Deploy now?", List.of(), "Yes, deploy [v2]!")))));
    assertEquals(ChatWire.Decision.ANSWER, structuredAnswer.decision());
    assertEquals("Yes, deploy [v2]!", structuredAnswer.answers().getFirst().own());

    var otherFallback =
        RunnerReplyParser.parse(
            Map.of(
                "decision",
                "answer",
                "answers",
                List.of(Map.of("question", "Pick", "other", "custom words"))));
    assertEquals("custom words", otherFallback.answers().getFirst().own());

    assertThrows(
        IllegalArgumentException.class,
        () ->
            RunnerReplyParser.parse(
                new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()).toString()),
        "unescaped Reply.toString() is rejected");
    assertThrows(IllegalArgumentException.class, () -> RunnerReplyParser.parse("answer"));
    assertThrows(IllegalArgumentException.class, () -> RunnerReplyParser.parse(null));

    var spec =
        new LocalRunnerChatExecutor.LaunchSpec(
            "acme",
            "ws-1",
            null,
            Harnesses.of("claude-code"),
            List.of("claude", "--print"),
            Map.of(
                "SAIL_COMPANY_SOCKET",
                "/var/lib/sail/co/s-abc.sock",
                "ENABLE_CLAUDEAI_MCP_SERVERS",
                "false",
                "SAIL_RUNNER_TOKEN",
                "must-not-forward"),
            true);
    var incusCmd = LocalRunnerChatExecutor.incusExecCommand(spec);
    assertEquals(
        List.of(
            "incus",
            "exec",
            "acme-ws-1",
            "--user",
            ContainerExec.DEV_UID,
            "--group",
            ContainerExec.DEV_GID,
            "--cwd",
            ContainerExec.DEV_WORKSPACE),
        incusCmd.subList(0, 9));
    assertTrue(incusCmd.contains("env"));
    assertTrue(incusCmd.contains("-u"));
    assertTrue(incusCmd.contains("SAIL_COMPANY_SOCKET=/var/lib/sail/co/s-abc.sock"));
    assertTrue(incusCmd.contains("ENABLE_CLAUDEAI_MCP_SERVERS=false"));
    assertFalse(incusCmd.stream().anyMatch(arg -> arg.contains("must-not-forward")));
    assertTrue(incusCmd.indexOf("--") < incusCmd.lastIndexOf("--"));
    assertEquals("claude", incusCmd.get(incusCmd.lastIndexOf("--") + 1));

    var claudeEnv =
        RunnerTurnParams.buildProcessEnv(
            Map.of("PATH", "/usr/bin"),
            Harnesses.of("claude-code"),
            true,
            Map.of(),
            "/var/lib/sail/co/s-1.sock");
    assertEquals("false", claudeEnv.get("ENABLE_CLAUDEAI_MCP_SERVERS"));
    assertEquals("/var/lib/sail/co/s-1.sock", claudeEnv.get("SAIL_COMPANY_SOCKET"));
    var codexEnv =
        RunnerTurnParams.buildProcessEnv(
            Map.of("PATH", "/usr/bin"), Harnesses.of("codex"), true, Map.of(), null);
    assertFalse(codexEnv.containsKey("ENABLE_CLAUDEAI_MCP_SERVERS"));

    // RunnerWorker rolls back LocalRunnerChatExecutor session WITH thread_id when proxy.openSession
    // fails so sessions never leak.
    var failingShell = shellOf(cmd -> new ShellExec.Result(1, "", "device attach failed"));
    var openedSessionId = new AtomicReference<String>();
    var finishParams = new AtomicReference<Map<String, Object>>();
    try (var chatExec =
            new LocalRunnerChatExecutor(
                launchSpec -> {
                  throw new IOException("unused");
                },
                (p, w) -> Optional.of(tempDir),
                Map::of);
        var proxy =
            new RemoteCompanySocketProxy(
                RunnerStore.Kind.CLOUD_INCUS,
                failingShell,
                tempDir.resolve("locks"),
                tempDir.resolve("co"),
                (tid, sid, req) ->
                    java.util.concurrent.CompletableFuture.completedFuture(
                        Map.of("response", "{}")))) {
      var spyChats =
          new RunnerChatExecutor() {
            @Override
            public void setEventSink(java.util.function.Consumer<Map<String, Object>> sink) {
              chatExec.setEventSink(sink);
            }

            @Override
            public Map<String, Object> open(Map<String, Object> params) throws Exception {
              var res = chatExec.open(params);
              openedSessionId.set((String) res.get("session"));
              return res;
            }

            @Override
            public Map<String, Object> say(Map<String, Object> params) throws Exception {
              return chatExec.say(params);
            }

            @Override
            public Map<String, Object> answer(Map<String, Object> params) throws Exception {
              return chatExec.answer(params);
            }

            @Override
            public Map<String, Object> stop(Map<String, Object> params) throws Exception {
              return chatExec.stop(params);
            }

            @Override
            public Map<String, Object> finish(Map<String, Object> params) throws Exception {
              finishParams.set(params);
              return chatExec.finish(params);
            }

            @Override
            public Map<String, Object> items(Map<String, Object> params) throws Exception {
              return chatExec.items(params);
            }

            @Override
            public Map<String, Object> sent(Map<String, Object> params) throws Exception {
              return chatExec.sent(params);
            }

            @Override
            public Map<String, Object> idle(Map<String, Object> params) throws Exception {
              return chatExec.idle(params);
            }

            @Override
            public void close() {
              chatExec.close();
            }
          };
      var worker =
          new RunnerWorker(
              new CloudIncusComputerExecutor(
                  new FakeIncusShell(), "zfs-pool", tempDir.resolve("locks")),
              spyChats,
              Map.of());
      worker.setCompanySocketProxy(proxy);
      assertThrows(
          Exception.class,
          () ->
              worker.handle(
                  "turn.open",
                  Map.of(
                      "project",
                      "acme",
                      "workspace",
                      "ws-1",
                      "thread_id",
                      "thr-rollback",
                      "company_socket",
                      true)));
      assertEquals(openedSessionId.get(), finishParams.get().get("session"));
      assertEquals("thr-rollback", finishParams.get().get("thread_id"));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              chatExec.say(
                  Map.of(
                      "session",
                      openedSessionId.get(),
                      "thread_id",
                      "thr-rollback",
                      "text",
                      "must-be-gone")),
          "rolled-back session must be removed from LocalRunnerChatExecutor");
    }

    var tooLongSpec =
        new LocalRunnerChatExecutor.LaunchSpec(
            "a".repeat(40),
            "b".repeat(30),
            null,
            Harnesses.of("claude-code"),
            List.of("claude"),
            Map.of(),
            false);
    assertThrows(
        IllegalArgumentException.class,
        () -> LocalRunnerChatExecutor.incusExecCommand(tooLongSpec));

    var capturedEnv = new AtomicReference<Map<String, String>>();
    try (var chatExec =
        new LocalRunnerChatExecutor(
            launchSpec -> {
              capturedEnv.set(launchSpec.env());
              throw new IOException("stop-after-capture");
            },
            (p, w) -> Optional.of(tempDir),
            () ->
                Map.of(
                    "PATH",
                    "/usr/bin:/bin",
                    "SAIL_RUNNER_TOKEN",
                    "sail_run_secret",
                    "SAIL_API_TOKEN",
                    "sail_api_secret",
                    "ANTHROPIC_API_KEY",
                    "sk-ant-trap"))) {
      assertThrows(
          IllegalArgumentException.class,
          () ->
              chatExec.open(
                  Map.of("project", "acme", "workspace", "ws-1", "model", "--evil-flag")));
      var opened = chatExec.open(Map.of("project", "acme", "workspace", "ws-1", "stored", false));
      var session = (String) opened.get("session");
      assertThrows(
          IOException.class, () -> chatExec.say(Map.of("session", session, "text", "hello")));
      assertFalse(capturedEnv.get().containsKey("SAIL_RUNNER_TOKEN"));
      assertFalse(capturedEnv.get().containsKey("SAIL_API_TOKEN"));
      assertFalse(capturedEnv.get().containsKey("ANTHROPIC_API_KEY"));
      assertEquals("/usr/bin:/bin", capturedEnv.get().get("PATH"));
    }

    var envCheckSpec =
        new LocalRunnerChatExecutor.LaunchSpec(
            "acme",
            "ws-1",
            tempDir,
            Harnesses.of("claude-code"),
            List.of("/bin/sh", "-c", "env"),
            Map.of("SAIL_RUNNER_TOKEN", "must_be_scrubbed", "KEEP_ME", "yes"),
            true);
    try (var realProc =
        LocalRunnerChatExecutor.defaultLauncher(RunnerStore.Kind.PERSONAL_MAC)
            .start(envCheckSpec)) {
      var envOutput = new BufferedReader(realProc.stdout()).lines().toList();
      assertFalse(
          envOutput.stream().anyMatch(line -> line.startsWith("SAIL_RUNNER_TOKEN=")),
          "defaultLauncher scrubs SAIL_RUNNER_TOKEN from real child process");
      assertTrue(envOutput.contains("KEEP_ME=yes"));
    }

    var tokenFile = tempDir.resolve("runner.token");
    Files.writeString(tokenFile, "sail_run_test_token\n");
    assertEquals(
        0,
        new CommandLine(new RunnerConnectCommand())
            .execute(
                "--url",
                "https://sail.example.com",
                "--token-file",
                tokenFile.toString(),
                "--kind",
                "cloud_incus",
                "--pool",
                "zfs-pool",
                "--max-computers",
                "8",
                "--dry-run"));
    assertEquals(
        1,
        new CommandLine(new RunnerConnectCommand())
            .execute(
                "--url",
                "https://sail.example.com",
                "--token-file",
                tokenFile.toString(),
                "--kind",
                "cloud_incus",
                "--max-computers",
                "0",
                "--dry-run"));
  }

  @FunctionalInterface
  private interface CommandHandler {
    ShellExec.Result run(List<String> command);
  }

  private static ShellExec shellOf(CommandHandler handler) {
    return new ShellExec() {
      @Override
      public Result exec(List<String> command) {
        return handler.run(command);
      }

      @Override
      public Result exec(List<String> command, Path workDir, Duration timeout) {
        return handler.run(command);
      }

      @Override
      public boolean isDryRun() {
        return false;
      }
    };
  }

  static final class FakeIncusShell implements ShellExec {
    final List<List<String>> commands = new ArrayList<>();
    final Map<String, FakeInstance> instances = new LinkedHashMap<>();
    final List<String> runningOperations = new ArrayList<>();
    boolean failGracefulStop;
    boolean failConfig;

    void addInstance(String name, String status, String pool, Map<String, String> config) {
      instances.put(name, new FakeInstance(name, status, pool, new LinkedHashMap<>(config)));
    }

    @Override
    public Result exec(List<String> command) throws IOException {
      return exec(command, null, Duration.ofSeconds(10));
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout) throws IOException {
      commands.add(List.copyOf(command));
      if (command.size() < 2 || !"incus".equals(command.getFirst())) {
        return new Result(1, "", "unexpected command");
      }
      return switch (command.get(1)) {
        case "storage" -> new Result(0, "[{\"name\":\"zfs-pool\",\"driver\":\"zfs\"}]", "");
        case "list" -> handleList(command);
        case "copy" -> handleCopy(command);
        case "init" -> handleInit(command);
        case "config" -> handleConfig(command);
        case "start" -> handleStart(command.get(2));
        case "stop" -> handleStop(command);
        case "delete" -> handleDelete(command);
        case "operation" -> handleOperations();
        default -> new Result(1, "", "unsupported incus subcommand: " + command.get(1));
      };
    }

    @Override
    public boolean isDryRun() {
      return false;
    }

    private Result handleList(List<String> command) {
      var filter = command.get(2).replace("^", "").replace("$", "");
      var found = instances.get(filter);
      if (found == null) {
        return new Result(0, "[]", "");
      }
      var entry = new LinkedHashMap<String, Object>();
      entry.put("name", found.name);
      entry.put("status", found.status);
      entry.put("config", found.config);
      entry.put("expanded_devices", Map.of("root", Map.of("pool", found.pool)));
      return new Result(0, "[" + YamlUtil.dumpJson(entry) + "]", "");
    }

    private Result handleCopy(List<String> command) {
      var source = command.get(2);
      var target = command.get(3);
      var baseName = source.contains("/") ? source.substring(0, source.indexOf('/')) : source;
      var src = instances.get(baseName);
      var pool = src != null ? src.pool : "zfs-pool";
      instances.put(target, new FakeInstance(target, "Stopped", pool, new LinkedHashMap<>()));
      return new Result(0, "", "");
    }

    private Result handleInit(List<String> command) {
      var target = command.get(3);
      instances.put(target, new FakeInstance(target, "Stopped", "zfs-pool", new LinkedHashMap<>()));
      return new Result(0, "", "");
    }

    private Result handleConfig(List<String> command) {
      if (failConfig) {
        return new Result(1, "", "injected config failure");
      }
      var target = instances.get(command.get(3));
      if (target == null) {
        return new Result(1, "", "not found");
      }
      for (var i = 4; i < command.size(); i++) {
        var kv = command.get(i);
        var eq = kv.indexOf('=');
        if (eq > 0) {
          target.config.put(kv.substring(0, eq), kv.substring(eq + 1));
        }
      }
      return new Result(0, "", "");
    }

    private Result handleStart(String name) {
      var target = instances.get(name);
      if (target == null) {
        return new Result(1, "", "not found");
      }
      target.status = "Running";
      return new Result(0, "", "");
    }

    private Result handleStop(List<String> command) {
      var forced = "--force".equals(command.get(2));
      var name = forced ? command.get(3) : command.get(2);
      if (!forced && failGracefulStop) {
        return new Result(1, "", "graceful stop timed out");
      }
      var target = instances.get(name);
      if (target != null) {
        target.status = "Stopped";
      }
      return new Result(0, "", "");
    }

    private Result handleDelete(List<String> command) {
      var name = command.getLast();
      instances.remove(name);
      return new Result(0, "", "");
    }

    private Result handleOperations() {
      if (runningOperations.isEmpty()) {
        return new Result(0, "[]", "");
      }
      var op =
          Map.of(
              "status",
              "Running",
              "resources",
              Map.of("instances", List.copyOf(runningOperations)));
      return new Result(0, "[" + YamlUtil.dumpJson(op) + "]", "");
    }
  }

  static final class FakeInstance {
    final String name;
    String status;
    final String pool;
    final Map<String, String> config;

    FakeInstance(String name, String status, String pool, Map<String, String> config) {
      this.name = name;
      this.status = status;
      this.pool = pool;
      this.config = config;
    }
  }
}
