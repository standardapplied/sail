/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.GracefulShutdown;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.InstantSource;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Server start: the server's operations are registered with its shutdown hook. */
class ServerStartCommandTest {

  @Test
  void theServersOperationsAreClosedAtItsShutdown(@TempDir Path dir) throws Exception {
    var shutdown = new GracefulShutdown();
    var said = new ByteArrayOutputStream();
    var out = System.out;
    try (var db = Sqlite.open(dir.resolve("sail.db"))) {
      ServerStartCommand.operations(db, shutdown);
      System.setOut(new PrintStream(said, true, StandardCharsets.UTF_8));
      try {
        shutdown.shutdown();
      } finally {
        System.setOut(out);
      }
    }

    assertEquals(
        "[shutdown] closed 1 resource(s) cleanly", said.toString(StandardCharsets.UTF_8).strip());
  }

  @Test
  void serverRunnersBootMarksStaleRunnersOfflineAndBindsOptionalTunnel(@TempDir Path dir)
      throws Exception {
    try (var db = Sqlite.open(dir.resolve("runners.db"))) {
      new SchemaManager(db).migrate();
      var runners =
          new RunnerStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.system());
      var enrolled =
          runners.enroll("stale-node", RunnerStore.Kind.CLOUD_INCUS, null, 8, "admin").value();
      runners.markOnline(enrolled.runner().id(), "linux", "amd64", "{}", 1);

      var disabledShutdown = new GracefulShutdown();
      var disabled = ServerRunners.boot("127.0.0.1", 0, runners, disabledShutdown);
      assertEquals(Optional.empty(), disabled.connectUrl());
      assertEquals(Optional.empty(), disabled.tunnel().connectUrl());
      assertEquals(
          RunnerStore.Status.OFFLINE,
          runners.findById(enrolled.runner().id()).orElseThrow().status());
      disabledShutdown.shutdown();

      int freePort;
      try (var probe = new ServerSocket(0)) {
        freePort = probe.getLocalPort();
      }
      var enabledShutdown = new GracefulShutdown();
      var enabled = ServerRunners.boot("127.0.0.1", freePort, runners, enabledShutdown);
      assertTrue(
          enabled.connectUrl().orElseThrow().endsWith(":" + freePort + "/v1/runner/connect"));
      assertEquals(enabled.connectUrl(), enabled.tunnel().connectUrl());
      enabled.tunnel().disconnect(enrolled.runner().id());
      enabledShutdown.shutdown();

      var ipv6Url =
          ServerRunners.connectUrlFor(new InetSocketAddress(InetAddress.ofLiteral("::1"), 7075));
      assertEquals("ws://[0:0:0:0:0:0:0:1]:7075/v1/runner/connect", ipv6Url);
      assertEquals(7075, URI.create(ipv6Url).getPort());
    }
  }
}
