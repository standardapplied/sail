/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.StandardSocketOptions;
import java.nio.channels.ServerSocketChannel;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Semaphore;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;

/**
 * Pure-JDK NIO TCP accept loop and bidirectional raw-byte splice engine backing {@code
 * PortalTcpDoor}. Bounds concurrent connections with a permit semaphore and closes all channels
 * deterministically on shutdown.
 */
public final class TcpPortalServer implements AutoCloseable {

  private static final int MAX_CONCURRENT_CONNECTIONS = 256;
  private static final int SPLICE_BUFFER_BYTES = 16 * 1024;

  private final InetSocketAddress bindAddress;
  private final Consumer<Socket> handler;
  private final Semaphore connectionPermits = new Semaphore(MAX_CONCURRENT_CONNECTIONS);
  private final Set<Socket> activeSockets = ConcurrentHashMap.newKeySet();
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private volatile ServerSocketChannel serverChannel;
  private volatile Thread acceptThread;

  public TcpPortalServer(InetSocketAddress bindAddress, Consumer<Socket> handler) {
    this.bindAddress = Objects.requireNonNull(bindAddress, "bindAddress");
    this.handler = Objects.requireNonNull(handler, "handler");
  }

  public void start() throws IOException {
    var channel = ServerSocketChannel.open();
    channel.setOption(StandardSocketOptions.SO_REUSEADDR, true);
    channel.bind(bindAddress);
    this.serverChannel = channel;
    this.acceptThread = Thread.ofVirtual().name("sail-portal-door").start(this::acceptLoop);
  }

  public int port() {
    var ch = serverChannel;
    if (ch == null) {
      return bindAddress.getPort();
    }
    try {
      return ((InetSocketAddress) ch.getLocalAddress()).getPort();
    } catch (IOException e) {
      return bindAddress.getPort();
    }
  }

  private void acceptLoop() {
    var ch = serverChannel;
    while (!closed.get() && ch != null && ch.isOpen()) {
      try {
        var clientChannel = ch.accept();
        if (!connectionPermits.tryAcquire()) {
          clientChannel.close();
          continue;
        }
        Thread.ofVirtual()
            .name("sail-portal-conn")
            .start(
                () -> {
                  try (var socket = clientChannel.socket()) {
                    activeSockets.add(socket);
                    try {
                      if (!closed.get()) {
                        handler.accept(socket);
                      }
                    } finally {
                      activeSockets.remove(socket);
                    }
                  } catch (IOException ignored) {
                    return;
                  } finally {
                    connectionPermits.release();
                  }
                });
      } catch (IOException e) {
        if (closed.get()) {
          return;
        }
        try {
          Thread.sleep(50);
        } catch (InterruptedException interrupted) {
          Thread.currentThread().interrupt();
          return;
        }
      }
    }
  }

  /** Splices raw bytes bidirectionally between client and upstream until either side closes. */
  public static void spliceBidirectional(
      InputStream clientIn,
      OutputStream clientOut,
      InputStream upstreamIn,
      OutputStream upstreamOut,
      PortalDialer.Connection upstream,
      Socket clientSocket) {
    var c2u =
        Thread.ofVirtual()
            .name("sail-portal-ws-c2u")
            .start(() -> pump(clientIn, upstreamOut, upstream, clientSocket));
    pump(upstreamIn, clientOut, upstream, clientSocket);
    try {
      c2u.join(2_000);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  private static void pump(
      InputStream in, OutputStream out, PortalDialer.Connection upstream, Socket clientSocket) {
    try {
      var buf = new byte[SPLICE_BUFFER_BYTES];
      int n;
      while ((n = in.read(buf)) >= 0) {
        out.write(buf, 0, n);
        out.flush();
      }
    } catch (IOException ignored) {
      var unused = ignored;
    } finally {
      try {
        upstream.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
      try {
        clientSocket.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
  }

  @Override
  public void close() {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    var ch = serverChannel;
    if (ch != null) {
      try {
        ch.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
    var t = acceptThread;
    if (t != null) {
      t.interrupt();
      try {
        t.join(1_000);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }
    for (var socket : activeSockets) {
      try {
        socket.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
    activeSockets.clear();
  }
}
