/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.PortalPorts;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Production {@link PortalDialer} that dials strictly inside a container's network namespace as the
 * unprivileged {@code dev} user (UID/GID 1000) via {@link ContainerExec#asDevUser} running a
 * container-native Python loopback bridge to {@code 127.0.0.1:<port>}. Avoids host-side SSRF,
 * avoids running as container root, and requires no host binary inside containers.
 */
public final class IncusPortalDialer implements PortalDialer {

  private static final int MAX_STDERR_BYTES = 4096;

  static final String BRIDGE_SCRIPT =
      """
      import os, socket, sys, threading
      p = int(sys.argv[1])
      if not (p in (80, 443) or 1024 <= p <= 65535) or p in (22, 25, 53, 111, 2375, 2376):
          sys.exit(2)
      s = socket.create_connection(("127.0.0.1", p), timeout=5)
      s.settimeout(30)
      def pump():
          try:
              while chunk := os.read(0, 16384):
                  s.sendall(chunk)
              s.shutdown(socket.SHUT_WR)
          except OSError:
              s.close()
      threading.Thread(target=pump, daemon=True).start()
      try:
          while chunk := s.recv(16384):
              sys.stdout.buffer.write(chunk)
              sys.stdout.buffer.flush()
      finally:
          s.close()
      """;

  @Override
  public Connection dial(String containerName, int port) throws IOException {
    var cmd = command(containerName, port);
    var process = new ProcessBuilder(cmd).start();
    return new ProcessConnection(process);
  }

  public static List<String> command(String containerName, int port) {
    NameValidator.requireValidProjectName(containerName);
    PortalPorts.requireAllowed(port);
    return ContainerExec.asDevUser(
        containerName, List.of("python3", "-I", "-u", "-c", BRIDGE_SCRIPT, Integer.toString(port)));
  }

  static final class ProcessConnection implements Connection {

    private final Process process;
    private final AtomicReference<String> stderr = new AtomicReference<>("");

    ProcessConnection(Process process) {
      this.process = process;
      Thread.ofVirtual()
          .name("sail-portal-stderr")
          .start(
              () -> {
                try (var err = process.getErrorStream()) {
                  var bytes = err.readNBytes(MAX_STDERR_BYTES);
                  stderr.set(new String(bytes, StandardCharsets.UTF_8).strip());
                } catch (IOException ignored) {
                  return;
                }
              });
    }

    @Override
    public InputStream input() {
      return process.getInputStream();
    }

    @Override
    public OutputStream output() {
      return process.getOutputStream();
    }

    String stderr() {
      return stderr.get();
    }

    @Override
    public void close() throws IOException {
      IOException failure = null;
      try {
        process.getOutputStream().close();
      } catch (IOException e) {
        failure = e;
      }
      try {
        process.getInputStream().close();
      } catch (IOException e) {
        if (failure == null) {
          failure = e;
        }
      } finally {
        process.descendants().forEach(ProcessHandle::destroyForcibly);
        process.destroyForcibly();
      }
      if (failure != null) {
        throw failure;
      }
    }
  }
}
