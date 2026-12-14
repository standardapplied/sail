/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.PortalPorts;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.util.concurrent.Callable;
import picocli.CommandLine.Command;
import picocli.CommandLine.Parameters;

/**
 * Hidden container-side TCP bridge invoked via {@code incus exec <container> -- sail _dial <port>}.
 * Connects strictly to {@code 127.0.0.1:<port>} for allowed portal ports and copies stdin to socket
 * and socket to stdout with virtual threads.
 */
@Command(
    name = "_dial",
    description = "Internal: bridge stdio to a local loopback TCP port.",
    hidden = true)
public final class DialCommand implements Callable<Integer> {

  private static final int CONNECT_TIMEOUT_MS = 5_000;
  private static final int IDLE_TIMEOUT_MS = 30_000;

  @Parameters(index = "0", description = "Loopback TCP port to dial.")
  private int port;

  @Override
  public Integer call() {
    return bridge(port, System.in, System.out);
  }

  public static int bridge(int port, InputStream in, OutputStream out) {
    if (!PortalPorts.isAllowed(port)) {
      System.err.println("Port " + port + " is not allowed.");
      return 2;
    }
    try (var socket = new Socket()) {
      var loopback = InetAddress.getByAddress(new byte[] {127, 0, 0, 1});
      socket.connect(new InetSocketAddress(loopback, port), CONNECT_TIMEOUT_MS);
      socket.setSoTimeout(IDLE_TIMEOUT_MS);
      var writer =
          Thread.ofVirtual()
              .name("sail-dial-in")
              .start(
                  () -> {
                    try {
                      in.transferTo(socket.getOutputStream());
                      socket.getOutputStream().flush();
                      socket.shutdownOutput();
                    } catch (IOException ignored) {
                      closeQuietly(socket);
                    }
                  });
      try {
        socket.getInputStream().transferTo(out);
        out.flush();
      } finally {
        writer.interrupt();
      }
      return 0;
    } catch (IOException e) {
      System.err.println("Dial 127.0.0.1:" + port + " failed: " + e.getMessage());
      return 1;
    }
  }

  private static void closeQuietly(Socket socket) {
    try {
      socket.close();
    } catch (IOException ignored) {
      return;
    }
  }
}
