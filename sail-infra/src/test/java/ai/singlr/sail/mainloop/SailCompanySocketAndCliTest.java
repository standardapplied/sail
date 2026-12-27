/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.Sail;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ClosesWhatItOpens;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.ByteBuffer;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.api.parallel.Execution;
import org.junit.jupiter.api.parallel.ExecutionMode;
import picocli.CommandLine;

/**
 * End-to-end {@code AF_UNIX} socket + {@code sail company} CLI tests covering all 9 subcommands,
 * POSIX permissions, stale/non-socket safety, slowloris timeout, invalid CLI exit codes, and FD
 * cleanup.
 */
@Execution(ExecutionMode.SAME_THREAD)
class SailCompanySocketAndCliTest {

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void allNineSubcommandsWorkEndToEndOverScopedUnixSocket() throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var privateDir = tempDir.resolve("r");
      var sock = privateDir.resolve("c.sock");
      Files.createDirectories(privateDir);
      try (var stale = ServerSocketChannel.open(StandardProtocolFamily.UNIX)) {
        stale.bind(UnixDomainSocketAddress.of(sock));
      }
      assertTrue(Files.exists(sock), "Stale unbound socket file should exist before start");

      var actions =
          new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.ASK_OUTBOUND, 0));
      try (var socket = SailCompanySocket.start(sock, actions)) {
        var perms = Files.getPosixFilePermissions(sock);
        assertEquals(
            Set.of(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE),
            perms,
            "Company socket must be 0600 owner-only");

        var chRes = runCli("company", "--socket", sock.toString(), "channels");
        assertEquals(0, chRes.exit(), chRes.out());
        var chJson = parse(chRes.out());
        assertEquals(true, chJson.get("ok"));
        var channels = (List<Map<String, Object>>) data(chJson).get("channels");
        assertEquals(2, channels.size());

        var thRes =
            runCli(
                "company", "threads", "--channel", world.opsChannelId, "--socket", sock.toString());
        assertEquals(0, thRes.exit(), thRes.out());
        var threads = (List<Map<String, Object>>) data(parse(thRes.out())).get("threads");
        assertTrue(threads.size() >= 2);

        var readRes = runCli("company", "--socket", sock.toString(), "thread", world.mainThreadId);
        assertEquals(0, readRes.exit(), readRes.out());
        var readData = data(parse(readRes.out()));
        assertEquals(world.mainThreadId, readData.get("thread_id"));
        assertFalse(((List<?>) readData.get("messages")).isEmpty());

        var mineTasksRes = runCli("company", "--socket", sock.toString(), "tasks", "--mine");
        assertEquals(0, mineTasksRes.exit(), mineTasksRes.out());
        var mineTasks = (List<Map<String, Object>>) data(parse(mineTasksRes.out())).get("tasks");
        assertEquals(1, mineTasks.size());
        assertEquals(world.mainThreadId, mineTasks.getFirst().get("thread_id"));

        var spawnRes =
            runCli(
                "company",
                "--socket",
                sock.toString(),
                "spawn",
                "--channel",
                world.opsChannelId,
                "--title",
                "Investigate Alerts",
                "--prompt",
                "Check error rate in prod",
                "--runtime",
                "harness");
        assertEquals(0, spawnRes.exit(), spawnRes.out());
        var spawnedId = (String) data(parse(spawnRes.out())).get("thread_id");
        assertNotNull(spawnedId);

        var ownPostRes =
            runCli(
                "company",
                "--socket",
                sock.toString(),
                "post",
                spawnedId,
                "Initial findings attached.",
                "--mention",
                world.bobId);
        assertEquals(0, ownPostRes.exit(), ownPostRes.out());
        assertEquals(true, parse(ownPostRes.out()).get("ok"));

        var crossPostRes =
            runCli(
                "company",
                "--socket",
                sock.toString(),
                "post",
                world.otherThreadId,
                "Cross-thread ping");
        assertEquals(
            CompanySocketClient.EXIT_APPROVAL_REQUIRED, crossPostRes.exit(), crossPostRes.out());
        assertEquals("approval_required", parse(crossPostRes.out()).get("status"));

        var taskSetRes =
            runCli(
                "company",
                "--socket",
                sock.toString(),
                "task",
                "set",
                world.mainThreadId,
                "--stage",
                "ready",
                "--accountable",
                world.adaId,
                "--needs",
                world.bobId);
        assertEquals(0, taskSetRes.exit(), taskSetRes.out());
        assertEquals(world.bobId, data(parse(taskSetRes.out())).get("needs"));

        var askRes =
            runCli(
                "company",
                "--socket",
                sock.toString(),
                "ask",
                "Approve Q4 rollout?",
                "--option",
                "Approve",
                "--option",
                "Defer");
        assertEquals(CompanySocketClient.EXIT_APPROVAL_REQUIRED, askRes.exit(), askRes.out());
        assertNotNull(parse(askRes.out()).get("ask_seq"));

        var inboxRes = runCli("company", "--socket", sock.toString(), "inbox");
        assertEquals(0, inboxRes.exit(), inboxRes.out());
        var inboxItems = (List<Map<String, Object>>) data(parse(inboxRes.out())).get("items");
        assertTrue(inboxItems.size() >= 2, "Inbox should contain approval + ask items");

        var restrictedRes =
            runCli(
                "company",
                "--socket",
                sock.toString(),
                "threads",
                "--channel",
                world.restrictedChannelId);
        assertEquals(CompanySocketClient.EXIT_ERROR, restrictedRes.exit(), restrictedRes.out());
        assertEquals(false, parse(restrictedRes.out()).get("ok"));
      }
      assertFalse(Files.exists(sock), "Socket file must be removed on close");
    }
  }

  @Test
  void refusesNonSocketPathsAndActiveListenersAndTimesOutSlowlorisClients() throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var actions = new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.AUTO, 0));

      var regularFile = tempDir.resolve("regular.txt");
      Files.writeString(regularFile, "do-not-delete", StandardCharsets.UTF_8);
      assertThrows(IOException.class, () -> SailCompanySocket.start(regularFile, actions));
      assertTrue(Files.exists(regularFile), "Refused regular file must never be deleted");

      var symlinkTarget = tempDir.resolve("target.txt");
      Files.writeString(symlinkTarget, "keep-me", StandardCharsets.UTF_8);
      var symlink = tempDir.resolve("link.sock");
      Files.createSymbolicLink(symlink, symlinkTarget);
      assertThrows(IOException.class, () -> SailCompanySocket.start(symlink, actions));
      assertTrue(Files.isSymbolicLink(symlink), "Refused symlink must never be deleted");

      var freshDir = tempDir.resolve("p");
      var sock = freshDir.resolve("s.sock");
      try (var socket = SailCompanySocket.start(sock, actions, Duration.ofSeconds(5))) {
        assertEquals(
            Set.of(
                PosixFilePermission.OWNER_READ,
                PosixFilePermission.OWNER_WRITE,
                PosixFilePermission.OWNER_EXECUTE),
            Files.getPosixFilePermissions(freshDir),
            "Newly created socket parent directory must be 0700");

        assertThrows(
            IOException.class,
            () -> SailCompanySocket.start(sock, actions),
            "Active listening socket must not be unlinked or replaced");

        var malformed = sendRaw(sock, "{not valid json\n");
        var malformedMap = parse(malformed);
        assertEquals(false, malformedMap.get("ok"));
        assertEquals("error", malformedMap.get("status"));

        var oversizedPayload = "x".repeat(SailCompanySocket.MAX_REQUEST_BYTES + 1024) + "\n";
        var oversized = sendRaw(sock, oversizedPayload);
        var oversizedMap = parse(oversized);
        assertEquals(false, oversizedMap.get("ok"));
        assertTrue(String.valueOf(oversizedMap.get("error")).contains("maximum size"));

        var unknown = CompanySocketClient.call(sock, "drop_database", Map.of());
        assertEquals(CompanySocketClient.EXIT_ERROR, unknown.exitCode());
        assertFalse(unknown.ok());

        var healthyAfter = CompanySocketClient.call(sock, "channels", Map.of());
        assertEquals(CompanySocketClient.EXIT_OK, healthyAfter.exitCode());
        assertTrue(healthyAfter.ok());
      }

      var slowSock = freshDir.resolve("slow.sock");
      try (var slowSocket = SailCompanySocket.start(slowSock, actions, Duration.ofMillis(200))) {
        try (var slowClient = SocketChannel.open(StandardProtocolFamily.UNIX)) {
          slowClient.connect(UnixDomainSocketAddress.of(slowSock));
          slowClient.write(ByteBuffer.wrap("{\"action\":\"chan".getBytes(StandardCharsets.UTF_8)));
          var sink = ByteBuffer.allocate(64);
          var eof = slowClient.read(sink);
          assertEquals(-1, eof, "Server must close slowloris connection once deadline elapses");
        }
      }
    }
  }

  @Test
  void invalidCliArgumentsExitOneNeverTwoAndSpawnForwardsFlags() throws Exception {
    assertEquals(
        CompanySocketClient.EXIT_ERROR,
        runCli("company", "spawn", "--unknown-flag").exit(),
        "Invalid CLI flag must exit 1 (EXIT_ERROR), never 2 (EXIT_APPROVAL_REQUIRED)");
    assertEquals(
        CompanySocketClient.EXIT_ERROR,
        runCli("company", "post").exit(),
        "Missing required positional args must exit 1, never 2");
    assertEquals(
        CompanySocketClient.EXIT_ERROR,
        runCli("company", "nonexistent-subcommand").exit(),
        "Unknown subcommand must exit 1, never 2");

    var bare = runCli("company");
    assertEquals(0, bare.exit());
    assertTrue(bare.out().contains("channels"));
    var bareTask = runCli("company", "task");
    assertEquals(0, bareTask.exit());
    assertTrue(bareTask.out().contains("set"));

    try (var world = new CompanyTestWorld(tempDir)) {
      var sock = tempDir.resolve("a").resolve("s.sock");
      ThreadSpawner customSpawner =
          (ch, parent, title, prompt, agent, runtime, creator) ->
              new ThreadSpawner.SpawnedThread(
                  "custom-child-1", ch, parent, title, prompt, agent, runtime, 1);
      var actions =
          new SailCompanyActions(
              world.stores,
              world.scope(ApprovalPolicy.ASK_OUTBOUND, 0),
              customSpawner,
              Set.of(),
              null);
      try (var socket = SailCompanySocket.start(sock, actions)) {
        var res =
            runCli(
                "company",
                "--socket",
                sock.toString(),
                "spawn",
                "--channel",
                world.opsChannelId,
                "--title",
                "Backend Audit",
                "--prompt",
                "Profile query latency",
                "--agent",
                "claude-code",
                "--runtime",
                "helios");
        assertEquals(0, res.exit(), res.out());
        var payload = data(parse(res.out()));
        assertEquals("custom-child-1", payload.get("thread_id"));
        assertEquals("claude-code", payload.get("agent"));
        assertEquals("helios", payload.get("runtime"));
      }
    }
  }

  @Test
  void closesAllFileDescriptorsCleanlyAndResolvesSocketPathFromEnv() throws Exception {
    assertEquals(
        Path.of("/tmp/custom.sock"),
        CompanySocketClient.resolveSocketPath(Path.of("/tmp/custom.sock"), k -> "/tmp/env.sock"));
    assertEquals(
        Path.of("/tmp/env.sock"),
        CompanySocketClient.resolveSocketPath(
            null, k -> CompanySocketClient.SOCKET_ENV.equals(k) ? "/tmp/env.sock" : null));
    assertEquals(
        CompanySocketClient.DEFAULT_SOCKET, CompanySocketClient.resolveSocketPath(null, k -> null));

    var missing =
        CompanySocketClient.call(
            tempDir.resolve("no.sock"), "channels", Map.of(), Duration.ofSeconds(2));
    assertEquals(CompanySocketClient.EXIT_ERROR, missing.exitCode());
    assertEquals(false, parse(missing.rawJson()).get("ok"));

    var before = ClosesWhatItOpens.baseline();
    try (var world = new CompanyTestWorld(tempDir)) {
      var sock = tempDir.resolve("f").resolve("s.sock");
      var actions = new SailCompanyActions(world.stores, world.scope(ApprovalPolicy.AUTO, 0));
      try (var socket = SailCompanySocket.start(sock, actions)) {
        var res = CompanySocketClient.call(sock, "channels", Map.of());
        assertEquals(0, res.exitCode());
      }
    }
    ClosesWhatItOpens.assertClosed("SailCompanySocket and CompanySocketClient", before);
  }

  private record CliResult(int exit, String out) {}

  private static CliResult runCli(String... args) {
    var origOut = System.out;
    var origErr = System.err;
    var outBuf = new ByteArrayOutputStream();
    var errBuf = new ByteArrayOutputStream();
    System.setOut(new PrintStream(outBuf, true, StandardCharsets.UTF_8));
    System.setErr(new PrintStream(errBuf, true, StandardCharsets.UTF_8));
    try {
      var exit = new CommandLine(new Sail()).execute(args);
      return new CliResult(exit, outBuf.toString(StandardCharsets.UTF_8).strip());
    } finally {
      System.setOut(origOut);
      System.setErr(origErr);
    }
  }

  private static String sendRaw(Path sock, String payload) throws Exception {
    try (var ch = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      ch.connect(UnixDomainSocketAddress.of(sock));
      var out = ByteBuffer.wrap(payload.getBytes(StandardCharsets.UTF_8));
      try {
        while (out.hasRemaining()) {
          ch.write(out);
        }
      } catch (Exception ignored) {
        // Server may close early after writing an oversized-request error.
      }
      var buf = new ByteArrayOutputStream();
      var chunk = ByteBuffer.allocate(4096);
      while (true) {
        chunk.clear();
        var n = ch.read(chunk);
        if (n <= 0) {
          break;
        }
        buf.write(chunk.array(), 0, n);
      }
      return buf.toString(StandardCharsets.UTF_8).strip();
    }
  }

  private static Map<String, Object> parse(String json) {
    return YamlUtil.parseJsonLine(json, CompanySocketClient.MAX_RESPONSE_BYTES);
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> data(Map<String, Object> resp) {
    return (Map<String, Object>) resp.get("data");
  }
}
