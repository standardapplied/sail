/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.CompanySocketMount;
import java.io.IOException;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.ByteBuffer;
import java.nio.channels.Selector;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.time.Duration;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Phaser;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Host-side scoped {@code AF_UNIX} domain socket exposing {@link SailCompanyActions} via
 * newline-delimited JSON. Bound on the Sail host to one {@link CompanyActionScope} with {@code
 * 0600} permissions, bounded concurrency, a per-request deadline, and a hard request byte ceiling
 * so zero auth tokens or secrets ever enter the sandbox container.
 */
public final class SailCompanySocket implements AutoCloseable {

  /** Hard per-request line ceiling (3 MiB) to accommodate 2 MiB knowledge payloads safely. */
  public static final int MAX_REQUEST_BYTES = 3 * 1024 * 1024;

  /** Hard limit on concurrent client connections served by one scoped socket. */
  public static final int MAX_CONCURRENT_CONNECTIONS = 32;

  /** Default server-side wall-clock deadline for reading a request and writing its response. */
  public static final Duration DEFAULT_REQUEST_TIMEOUT = Duration.ofSeconds(35);

  /** Extended deadline for host-streamed file publishing and 50 MiB resumable cloud uploads. */
  public static final Duration EXTENDED_REQUEST_TIMEOUT = Duration.ofSeconds(135);

  private static final Duration CLOSE_JOIN_TIMEOUT = Duration.ofSeconds(2);
  private static final Set<PosixFilePermission> OWNER_ONLY =
      Set.of(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE);
  private static final Set<PosixFilePermission> CONTAINER_SOCK =
      Set.of(
          PosixFilePermission.OWNER_READ,
          PosixFilePermission.OWNER_WRITE,
          PosixFilePermission.GROUP_READ,
          PosixFilePermission.GROUP_WRITE,
          PosixFilePermission.OTHERS_READ,
          PosixFilePermission.OTHERS_WRITE);

  private final Path socketPath;
  private final SailCompanyActions actions;
  private final ServerSocketChannel server;
  private final Duration requestTimeout;
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private final Set<SocketChannel> activeClients = ConcurrentHashMap.newKeySet();
  private final Semaphore connectionSlots = new Semaphore(MAX_CONCURRENT_CONNECTIONS);
  private final Phaser activeHandlers = new Phaser(1);
  private final Thread acceptThread;

  private SailCompanySocket(
      Path socketPath,
      SailCompanyActions actions,
      ServerSocketChannel server,
      Duration requestTimeout) {
    this.socketPath = socketPath;
    this.actions = actions;
    this.server = server;
    this.requestTimeout = requestTimeout;
    this.acceptThread = Thread.ofVirtual().name("sail-co-sock").start(this::acceptLoop);
  }

  /**
   * Binds and starts a scoped Unix domain socket at {@code socketPath} with {@code 0600} POSIX
   * permissions, safely cleaning up any confirmed-stale socket file first.
   */
  public static SailCompanySocket start(Path socketPath, SailCompanyActions actions)
      throws IOException {
    return start(socketPath, actions, DEFAULT_REQUEST_TIMEOUT);
  }

  /**
   * Binds and starts a scoped Unix domain socket inside a container-mounted leaf directory whose
   * grandparent is {@code 0700} host-only, setting {@code 0666} on the socket so the mounted
   * container's unprivileged {@code dev} user can connect cleanly.
   */
  public static SailCompanySocket startForContainer(Path socketPath, SailCompanyActions actions)
      throws IOException {
    return start(socketPath, actions, DEFAULT_REQUEST_TIMEOUT, true);
  }

  static SailCompanySocket start(
      Path socketPath, SailCompanyActions actions, Duration requestTimeout) throws IOException {
    return start(socketPath, actions, requestTimeout, false);
  }

  private static SailCompanySocket start(
      Path socketPath,
      SailCompanyActions actions,
      Duration requestTimeout,
      boolean containerMounted)
      throws IOException {
    Objects.requireNonNull(socketPath, "socketPath");
    Objects.requireNonNull(actions, "actions");
    Objects.requireNonNull(requestTimeout, "requestTimeout");
    if (containerMounted) {
      var parent = socketPath.getParent();
      if (parent == null) {
        throw new IOException("Container company socket path must have a parent: " + socketPath);
      }
      CompanySocketMount.prepareContainerDirs(parent.getParent(), parent);
      CompanyWire.cleanStaleSocket(socketPath);
    } else {
      CompanyWire.prepareSocketPath(socketPath);
    }
    var server = ServerSocketChannel.open(StandardProtocolFamily.UNIX);
    var bound = false;
    try {
      server.bind(UnixDomainSocketAddress.of(socketPath));
      bound = true;
      Files.setPosixFilePermissions(socketPath, containerMounted ? CONTAINER_SOCK : OWNER_ONLY);
    } catch (IOException | RuntimeException failed) {
      closeQuietly(server);
      if (bound) {
        Files.deleteIfExists(socketPath);
      }
      throw failed;
    }
    return new SailCompanySocket(socketPath, actions, server, requestTimeout);
  }

  public Path socketPath() {
    return socketPath;
  }

  private void acceptLoop() {
    while (!closed.get()) {
      try {
        var client = server.accept();
        if (!connectionSlots.tryAcquire()) {
          closeQuietly(client);
          continue;
        }
        activeClients.add(client);
        if (closed.get()) {
          activeClients.remove(client);
          closeQuietly(client);
          connectionSlots.release();
          break;
        }
        activeHandlers.register();
        Thread.ofVirtual().name("sail-co-conn").start(() -> handleClient(client));
      } catch (IOException e) {
        if (!closed.get()) {
          break;
        }
      }
    }
  }

  private void handleClient(SocketChannel client) {
    var deadlineNanos = System.nanoTime() + requestTimeout.toNanos();
    try (client;
        var selector = Selector.open()) {
      client.configureBlocking(false);
      var key = client.register(selector, 0);
      var read =
          CompanyWire.readBoundedLine(
              client,
              selector,
              key,
              MAX_REQUEST_BYTES,
              deadlineNanos,
              "Timed out reading company request");
      if (read == null) {
        return;
      }
      var writeDeadlineNanos = deadlineNanos;
      if (requestTimeout.equals(DEFAULT_REQUEST_TIMEOUT)
          && !read.oversized()
          && CompanySocketClient.isLongRunningRequest(read.line())) {
        writeDeadlineNanos = System.nanoTime() + EXTENDED_REQUEST_TIMEOUT.toNanos();
      }
      var response =
          read.oversized()
              ? CompanyReadActions.error(
                  "Request exceeded maximum size of " + MAX_REQUEST_BYTES + " bytes")
              : CompanyWire.dispatchLine(read.line(), MAX_REQUEST_BYTES, actions);
      var wire = (YamlUtil.dumpJson(response) + "\n").getBytes(StandardCharsets.UTF_8);
      CompanyWire.writeAll(
          client,
          selector,
          key,
          ByteBuffer.wrap(wire),
          writeDeadlineNanos,
          "Timed out writing company response");
      client.shutdownOutput();
      if (read.oversized()) {
        drainPeerQuietly(client);
      }
    } catch (IOException ignored) {
      // Peer disconnected, timed out, or socket closed; accept loop stays healthy.
    } finally {
      activeClients.remove(client);
      connectionSlots.release();
      activeHandlers.arriveAndDeregister();
    }
  }

  private static void drainPeerQuietly(SocketChannel client) {
    try {
      var sink = ByteBuffer.allocate(4096);
      for (var i = 0; i < 8; i++) {
        sink.clear();
        if (client.read(sink) <= 0) {
          break;
        }
      }
    } catch (IOException ignored) {
      // Best-effort drain so peer reads the error JSON instead of ECONNRESET.
    }
  }

  private static void closeQuietly(AutoCloseable resource) {
    try {
      resource.close();
    } catch (Exception ignored) {
      // Best-effort cleanup during bind failure or shutdown.
    }
  }

  /**
   * Immediately stops accepting connections and unlinks {@code socketPath} synchronously so a
   * subsequent turn can rebind cleanly, while draining in-flight handlers on a background virtual
   * thread so non-blocking callers (such as {@code ChatLog.Tap}) never stall.
   */
  public void closeNonBlocking() throws IOException {
    if (closed.compareAndSet(false, true)) {
      try {
        server.close();
      } finally {
        Files.deleteIfExists(socketPath);
        Thread.ofVirtual()
            .name("sail-co-sock-drain")
            .start(
                () -> {
                  activeClients.forEach(SailCompanySocket::closeQuietly);
                  acceptThread.interrupt();
                  awaitShutdown();
                });
      }
    }
  }

  @Override
  public void close() throws IOException {
    if (closed.compareAndSet(false, true)) {
      try {
        server.close();
      } finally {
        activeClients.forEach(SailCompanySocket::closeQuietly);
        acceptThread.interrupt();
        awaitShutdown();
        Files.deleteIfExists(socketPath);
      }
    }
  }

  private void awaitShutdown() {
    try {
      acceptThread.join(CLOSE_JOIN_TIMEOUT);
      var phase = activeHandlers.arrive();
      activeHandlers.awaitAdvanceInterruptibly(
          phase, CLOSE_JOIN_TIMEOUT.toMillis(), TimeUnit.MILLISECONDS);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    } catch (TimeoutException ignored) {
      // Bounded shutdown wait elapsed.
    }
  }
}
