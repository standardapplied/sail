/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.PortalPorts;
import ai.singlr.sail.engine.DirectContainerDialer;
import ai.singlr.sail.engine.IncusPortalDialer;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.time.InstantSource;
import java.util.Map;
import java.util.Objects;

/**
 * Worker-side handler accepting multiplexed {@code kind="portal"} binary streams from the control
 * plane and bridging them to {@code 127.0.0.1:<port>} inside the target Incus container (via {@link
 * IncusPortalDialer}) or strictly loopback on {@code personal_mac}.
 */
public final class RemotePortalBridge {

  private static final int BUFFER_BYTES = 16 * 1024;
  private static final int CONNECT_TIMEOUT_MS = 5000;

  private final RunnerStore.Kind kind;
  private final PortalDialer incusDialer;

  public RemotePortalBridge(RunnerStore.Kind kind) {
    this(
        kind,
        new DirectContainerDialer(
            new ShellExecutor(false), new IncusPortalDialer(), InstantSource.system()));
  }

  RemotePortalBridge(RunnerStore.Kind kind, PortalDialer incusDialer) {
    this.kind = Objects.requireNonNull(kind, "kind");
    this.incusDialer = Objects.requireNonNull(incusDialer, "incusDialer");
  }

  /** Evicts cached container IP state when a workspace stops, deletes, or recreates. */
  public void evict(String project, String workspace) {
    if (kind != RunnerStore.Kind.CLOUD_INCUS || project == null || workspace == null) {
      return;
    }
    var container =
        "main".equals(workspace) ? project : IncusRunnerCli.instanceName(project, workspace);
    incusDialer.evict(container);
  }

  public void openPortal(Map<String, Object> header, RunnerStreamMux.MultiplexedStream stream)
      throws IOException {
    var project = header.get("project") instanceof String s ? s : null;
    var workspace = header.get("workspace") instanceof String s ? s : null;
    var port = header.get("port") instanceof Number n ? n.intValue() : -1;
    NameValidator.requireValidProjectName(project);
    NameValidator.requireValidWorkspaceName(workspace);
    PortalPorts.requireAllowed(port);

    PortalDialer.Connection conn;
    if (kind == RunnerStore.Kind.CLOUD_INCUS) {
      var container =
          "main".equals(workspace) ? project : IncusRunnerCli.instanceName(project, workspace);
      conn = incusDialer.dial(container, port);
    } else {
      conn = dialLoopback(port);
    }
    bridge(conn, stream);
  }

  private static PortalDialer.Connection dialLoopback(int port) throws IOException {
    var socket = new Socket();
    socket.connect(
        new InetSocketAddress(InetAddress.getLoopbackAddress(), port), CONNECT_TIMEOUT_MS);
    socket.setTcpNoDelay(true);
    var in = socket.getInputStream();
    var out = socket.getOutputStream();
    return new PortalDialer.Connection() {
      @Override
      public InputStream input() {
        return in;
      }

      @Override
      public OutputStream output() {
        return out;
      }

      @Override
      public void close() throws IOException {
        socket.close();
      }
    };
  }

  private static void bridge(
      PortalDialer.Connection conn, RunnerStreamMux.MultiplexedStream stream) {
    Thread.ofVirtual()
        .name("sail-portal-mux-to-target")
        .start(() -> pumpAndClose(stream.inputStream(), conn.output(), conn, stream));
    Thread.ofVirtual()
        .name("sail-portal-target-to-mux")
        .start(() -> pumpAndClose(conn.input(), stream.outputStream(), conn, stream));
  }

  private static void pumpAndClose(
      InputStream in,
      OutputStream out,
      PortalDialer.Connection conn,
      RunnerStreamMux.MultiplexedStream stream) {
    try {
      var buf = new byte[BUFFER_BYTES];
      int n;
      while ((n = in.read(buf)) != -1) {
        out.write(buf, 0, n);
        out.flush();
      }
    } catch (IOException ignored) {
      var unused = ignored;
    } finally {
      stream.closeQuietly();
      try {
        conn.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
  }
}
