/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.runner.WebSocketHandshake;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadStore;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class RunnerWiringTest {

  @Test
  void chatOfThreadWithRemoteRoutesBothLocalAndRemoteSessionsAndEnforcesPersonalMacGate(
      @TempDir Path tempDir) throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      var runners = bench.stores.runners();
      var registry = new RunnerRegistry((id, ev) -> {}, (id, frame) -> {}, runners::markOffline);
      var remoteSeam = bench.chat.host.forThreads().withRemote(runners, registry);

      var ch = bench.stores.channels().createChannel(bench.samId, "c-wire", "wire").value();
      var localThread =
          bench
              .stores
              .threads()
              .createThread(
                  bench.samId,
                  ch.id(),
                  "t-loc",
                  "Local",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var localSession =
          remoteSeam.open(localThread.id(), bench.samId, "acme", "try", "claude-code", true);
      remoteSeam.say(localSession, "hello", Ids.newId().toString());
      assertThrows(
          ApiException.class,
          () ->
              remoteSeam.answer(
                  localSession,
                  "req-1",
                  new ChatWire.Reply(ChatWire.Decision.DENY, "no", List.of())));
      remoteSeam.stop(localSession);
      remoteSeam.end(localSession);
      assertFalse(remoteSeam.stop("unknown-session"));
      remoteSeam.end("unknown-session");

      var remoteThread =
          bench
              .stores
              .threads()
              .createThread(
                  bench.samId,
                  ch.id(),
                  "t-rem",
                  "Remote",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var enrolled =
          runners.enroll("node-1", RunnerStore.Kind.CLOUD_INCUS, null, 8, bench.samId).value();
      bench.chat.db.execute(
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
              + " runner_id) VALUES (?, 'acme', 'ws-r', 'running', 0, ?, ?)",
          remoteThread.id(),
          Instant.parse("2026-12-14T12:00:00Z"),
          enrolled.runner().id());

      try (var door =
          new RunnerTunnelDoor(new InetSocketAddress("127.0.0.1", 0), runners, registry)) {
        door.start();
        var connected = new CountDownLatch(1);
        var endpoint =
            URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
        try (var client =
            new RunnerClient(
                new RunnerClient.Config(
                    endpoint,
                    enrolled.token(),
                    "cloud_incus",
                    "linux",
                    "amd64",
                    Map.of(),
                    Duration.ofSeconds(30),
                    Duration.ofSeconds(30)),
                (method, params) -> {
                  if ("turn.say".equals(method) && "boom".equals(params.get("text"))) {
                    throw new IllegalStateException("remote-boom");
                  }
                  return switch (method) {
                    case "turn.open" -> Map.of("session", "rem-sess-1");
                    case "turn.stop" -> Map.of("stopping", true);
                    default -> Map.of("ok", true);
                  };
                },
                frame -> {},
                () -> {
                  connected.countDown();
                  return 0;
                })) {
          client.startAsync();
          assertTrue(connected.await(5, TimeUnit.SECONDS));
          assertTrue(registry.isOnline(enrolled.runner().id()));

          var remSession =
              remoteSeam.open(remoteThread.id(), bench.samId, "acme", "ws-r", "claude-code", true);
          assertEquals("rem-sess-1", remSession);
          remoteSeam.say(remSession, "hi", "cl-r1");
          remoteSeam.answer(
              remSession, "req-1", new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()));
          assertTrue(remoteSeam.stop(remSession));
          var internal =
              assertThrows(ApiException.class, () -> remoteSeam.say(remSession, "boom", "cl-r2"));
          assertEquals(ErrorCode.INTERNAL.code(), internal.code());
          remoteSeam.end(remSession);
        }
      }

      var bobId = bench.chat.fdes.add("bob", "Bob", "bob@example.com", "member").id();
      var bobMac =
          runners.enroll("bob-mac", RunnerStore.Kind.PERSONAL_MAC, bobId, 4, bobId).value();
      bench.chat.db.execute(
          "UPDATE thread_computers SET runner_id = ? WHERE thread_id = ?",
          bobMac.runner().id(),
          remoteThread.id());
      assertThrows(
          MessagingRefusedException.class,
          () ->
              remoteSeam.open(remoteThread.id(), bench.samId, "acme", "ws-r", "claude-code", true));

      var titles =
          new TerminalSessionTitleStore(
              bench.stores.db(), bench.stores.streamLog(), bench.stores.clock());
      var threadComputers =
          new ThreadComputers(
              bench.stores.computers(),
              titles,
              bench.chat.fdes,
              Optional.empty(),
              new RemoteThreadTerminals(runners, Optional.empty(), titles, bench.turns),
              bench.turns);
      assertThrows(
          MessagingRefusedException.class,
          () -> threadComputers.computer(bench.samId, remoteThread.id()));

      var samMac =
          runners
              .enroll("sam-mac", RunnerStore.Kind.PERSONAL_MAC, bench.samId, 4, bench.samId)
              .value();
      bench.chat.db.execute(
          "UPDATE thread_computers SET runner_id = ? WHERE thread_id = ?",
          samMac.runner().id(),
          remoteThread.id());
      assertThrows(
          MessagingConflictException.class,
          () -> threadComputers.computer(bench.samId, remoteThread.id()));
    }
  }
}
