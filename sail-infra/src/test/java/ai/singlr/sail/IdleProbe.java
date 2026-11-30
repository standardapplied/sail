/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import com.sun.net.httpserver.HttpServer;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;

/**
 * A process set up as {@link Main} sets up every process, serving HTTP with the JDK's server: it
 * prints what its server's {@code Keep-Alive} answer to an HTTP/1.0 keep-alive request says, the
 * idle time that server keeps a connection. Run as a process of its own, so no other test's JVM is
 * set up by it.
 */
final class IdleProbe {

  private IdleProbe() {}

  public static void main(String[] args) throws IOException {
    Main.configureTheJdk();
    var loopback = InetAddress.getLoopbackAddress();
    var server = HttpServer.create(new InetSocketAddress(loopback, 0), 0);
    server.createContext(
        "/",
        exchange -> {
          exchange.sendResponseHeaders(204, -1);
          exchange.close();
        });
    server.start();
    try (var socket = new Socket(loopback, server.getAddress().getPort())) {
      socket.setSoTimeout(10_000);
      socket
          .getOutputStream()
          .write(
              "GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n"
                  .getBytes(StandardCharsets.US_ASCII));
      var head =
          new BufferedReader(
              new InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII));
      for (var line = head.readLine(); line != null && !line.isEmpty(); line = head.readLine()) {
        if (line.regionMatches(true, 0, "Keep-Alive:", 0, "Keep-Alive:".length())) {
          System.out.println(line.substring(line.indexOf(':') + 1).strip());
        }
      }
    } finally {
      server.stop(0);
    }
  }
}
