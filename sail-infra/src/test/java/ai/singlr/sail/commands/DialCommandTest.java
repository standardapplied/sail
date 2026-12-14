/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.IncusPortalDialer;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.nio.charset.StandardCharsets;
import java.util.List;
import org.junit.jupiter.api.Test;

class DialCommandTest {

  @Test
  void bridgesStdinAndStdoutToLocalLoopbackPort() throws Exception {
    try (var server = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
      var port = server.getLocalPort();
      var echo =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try (var client = server.accept()) {
                      var received = client.getInputStream().readAllBytes();
                      client
                          .getOutputStream()
                          .write(
                              ("echo:" + new String(received, StandardCharsets.UTF_8))
                                  .getBytes(StandardCharsets.UTF_8));
                      client.getOutputStream().flush();
                    } catch (IOException ignored) {
                      return;
                    }
                  });
      var in = new ByteArrayInputStream("hello-portal".getBytes(StandardCharsets.UTF_8));
      var out = new ByteArrayOutputStream();

      var code = DialCommand.bridge(port, in, out);
      echo.join(5_000);

      assertEquals(0, code);
      assertEquals("echo:hello-portal", out.toString(StandardCharsets.UTF_8));
    }
  }

  @Test
  void refusesPrivilegedAndBlockedPorts() {
    var in = new ByteArrayInputStream(new byte[0]);
    var out = new ByteArrayOutputStream();

    assertEquals(2, DialCommand.bridge(22, in, out));
    assertEquals(2, DialCommand.bridge(53, in, out));
    assertEquals(2, DialCommand.bridge(2375, in, out));
  }

  @Test
  void returnsOneWhenLoopbackPortIsClosed() throws Exception {
    int closedPort;
    try (var server = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
      closedPort = server.getLocalPort();
    }
    var code =
        DialCommand.bridge(
            closedPort, new ByteArrayInputStream(new byte[0]), new ByteArrayOutputStream());

    assertEquals(1, code);
  }

  @Test
  void incusPortalDialerRunsAsDevUserWithContainerNativePythonBridge() throws Exception {
    var cmd = IncusPortalDialer.command("acme-ws1", 3000);
    assertEquals(
        List.of("incus", "exec", "acme-ws1", "--user", "1000", "--group", "1000"),
        cmd.subList(0, 7));
    var sep = cmd.indexOf("--");
    assertTrue(sep > 0);
    var inner = cmd.subList(sep + 1, cmd.size());
    assertEquals(List.of("python3", "-I", "-u", "-c"), inner.subList(0, 4));
    assertEquals("3000", inner.getLast());
    assertThrows(IllegalArgumentException.class, () -> IncusPortalDialer.command("acme-ws1", 22));
    assertThrows(
        IllegalArgumentException.class, () -> IncusPortalDialer.command("bad name!", 3000));

    var script = inner.get(4);
    try (var server = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
      var port = server.getLocalPort();
      var echo =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try (var client = server.accept()) {
                      var received = client.getInputStream().readAllBytes();
                      client
                          .getOutputStream()
                          .write(
                              ("py:" + new String(received, StandardCharsets.UTF_8))
                                  .getBytes(StandardCharsets.UTF_8));
                      client.getOutputStream().flush();
                    } catch (IOException ignored) {
                      return;
                    }
                  });
      var proc =
          new ProcessBuilder("python3", "-I", "-u", "-c", script, Integer.toString(port)).start();
      try (var out = proc.getOutputStream();
          var in = proc.getInputStream();
          var err = proc.getErrorStream()) {
        out.write("ping".getBytes(StandardCharsets.UTF_8));
        out.close();
        var response = new String(in.readAllBytes(), StandardCharsets.UTF_8);
        err.readAllBytes();
        assertEquals(0, proc.waitFor());
        echo.join(5_000);
        assertEquals("py:ping", response);
      } finally {
        proc.destroyForcibly();
      }
    }

    var refused = new ProcessBuilder("python3", "-I", "-u", "-c", script, "22").start();
    try (var out = refused.getOutputStream();
        var in = refused.getInputStream();
        var err = refused.getErrorStream()) {
      out.close();
      in.readAllBytes();
      err.readAllBytes();
      assertEquals(2, refused.waitFor());
    } finally {
      refused.destroyForcibly();
    }
  }
}
