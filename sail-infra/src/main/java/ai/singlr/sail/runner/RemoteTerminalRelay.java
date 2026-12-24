/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.StandardSocketOptions;
import java.nio.ByteBuffer;
import java.nio.channels.Channels;
import java.nio.channels.SocketChannel;
import java.nio.channels.WritableByteChannel;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Control-plane remote terminal & files relay. Issues short-lived single-use tickets pointing at
 * the control plane's {@link RunnerTunnelDoor} listener, redeems {@code SAILPT10} {@code
 * Hello(ticket)} connections demuxed by {@link RunnerTunnelDoor}, and transparently bridges raw
 * {@code SAILPT10} bytes over {@link RunnerStreamMux} to the target runner's embedded {@link
 * RunnerPtyHost}. Also lists remote sessions via {@code pty.sessions} RPC.
 */
public final class RemoteTerminalRelay {

  /** Single-use remote terminal/files ticket payload. */
  public record IssuedTicket(String ticket, String address, String expiresAt, String wsUrl) {
    public IssuedTicket(String ticket, String address, String expiresAt) {
      this(ticket, address, expiresAt, null);
    }
  }

  private static final int MAX_TICKETS = 1024;
  private static final int TICKET_FRAME_LIMIT = 256;
  private static final int UNTICKETED_TIMEOUT_MS = 5000;
  private static final int BUFFER_BYTES = 16 * 1024;
  private static final Duration STREAM_OPEN_TIMEOUT = Duration.ofSeconds(10);
  private static final Duration LIST_RPC_TIMEOUT = Duration.ofSeconds(10);

  private record PendingTicket(
      String ticket,
      String runnerId,
      String ownerId,
      String handle,
      String action,
      String project,
      String workspace,
      String session,
      Instant expiresAt) {}

  private final RunnerRegistry registry;
  private final InetSocketAddress advertisedAddress;
  private final String wsUrl;
  private final ConcurrentHashMap<String, PendingTicket> tickets = new ConcurrentHashMap<>();

  public RemoteTerminalRelay(RunnerRegistry registry, InetSocketAddress advertisedAddress) {
    this(registry, advertisedAddress, null);
  }

  public RemoteTerminalRelay(
      RunnerRegistry registry, InetSocketAddress advertisedAddress, String wsUrl) {
    this.registry = Objects.requireNonNull(registry, "registry");
    this.advertisedAddress = Objects.requireNonNull(advertisedAddress, "advertisedAddress");
    this.wsUrl = wsUrl != null && !wsUrl.isBlank() ? wsUrl : null;
  }

  public InetSocketAddress advertisedAddress() {
    return advertisedAddress;
  }

  /** Issues a single-use remote terminal or files ticket bound to {@code runnerId}. */
  public IssuedTicket issueTicket(
      String runnerId,
      String ownerId,
      String handle,
      String action,
      String project,
      String workspace,
      String session)
      throws IOException {
    if (!registry.isOnline(runnerId)) {
      throw new IOException("Remote runner is currently offline.");
    }
    pruneExpired();
    if (tickets.size() >= MAX_TICKETS) {
      throw new IOException("Too many pending remote terminal tickets.");
    }
    var token = "rt-" + Secrets.hex(24);
    var expiresAt = DateTimeUtils.now().plus(PtyMessage.TICKET_LIFE);
    tickets.put(
        token,
        new PendingTicket(
            token, runnerId, ownerId, handle, action, project, workspace, session, expiresAt));
    return new IssuedTicket(
        token, ListenConfig.hostPort(advertisedAddress), DateTimeUtils.format(expiresAt), wsUrl);
  }

  /** Lists live sessions on {@code runnerId} for {@code handle}, optionally filtered. */
  public List<PtyMessage.SessionInfo> listSessions(
      String runnerId, String handle, String project, String workspace) {
    return tryListSessions(runnerId, handle, project, workspace).orElse(List.of());
  }

  /**
   * Lists live sessions on {@code runnerId} for {@code handle}, distinguishing an authoritative
   * empty list ({@code Optional.of(List.of())}) from an offline runner or transient RPC failure
   * ({@code Optional.empty()}).
   */
  public Optional<List<PtyMessage.SessionInfo>> tryListSessions(
      String runnerId, String handle, String project, String workspace) {
    return tryListSessions(runnerId, handle, project, workspace, LIST_RPC_TIMEOUT);
  }

  /**
   * Lists live sessions on {@code runnerId} for {@code handle} with an explicit RPC timeout,
   * distinguishing an authoritative empty list from an offline runner or transient RPC failure.
   */
  public Optional<List<PtyMessage.SessionInfo>> tryListSessions(
      String runnerId, String handle, String project, String workspace, Duration timeout) {
    if (!registry.isOnline(runnerId)) {
      return Optional.empty();
    }
    var params = new LinkedHashMap<String, Object>();
    params.put("handle", handle);
    if (project != null && !project.isBlank()) {
      params.put("project", project);
    }
    if (workspace != null && !workspace.isBlank()) {
      params.put("workspace", workspace);
    }
    try {
      var res = RunnerRpc.invoke(registry, runnerId, "pty.sessions", params, timeout);
      return Optional.of(PtySessionCodec.decodeList(res));
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return Optional.empty();
    } catch (Exception failed) {
      return Optional.empty();
    }
  }

  /**
   * Opens a direct in-process {@code SAILPT10} stream over {@link RunnerStreamMux} to {@code
   * runnerId}'s embedded {@link RunnerPtyHost} without traversing an external TCP socket. The
   * returned stream is positioned right before {@code PtyMessage.Welcome}.
   */
  public RunnerStreamMux.MultiplexedStream openDirectStream(
      String runnerId,
      String handle,
      String action,
      String project,
      String workspace,
      String session)
      throws IOException {
    if (!registry.isOnline(runnerId)) {
      throw new IOException("Remote runner is currently offline.");
    }
    var header = new LinkedHashMap<String, Object>();
    header.put("kind", "pty");
    header.put("handle", handle);
    header.put("action", action);
    header.put("project", project);
    header.put("workspace", workspace);
    if (session != null && !session.isBlank()) {
      header.put("session", session);
    }
    return registry.openStream(runnerId, header, STREAM_OPEN_TIMEOUT);
  }

  /**
   * Handles a raw {@code SAILPT10} TCP connection demuxed by {@link RunnerTunnelDoor} after seeing
   * the 4-byte {@code "SAIL"} prefix. Redeems the single-use ticket and bridges bytes to the target
   * runner's embedded {@link RunnerPtyHost}.
   */
  public void handleRawProtocol(SocketChannel socket, InputStream in, OutputStream out)
      throws IOException {
    var rawSocket = socket.socket();
    rawSocket.setSoTimeout(UNTICKETED_TIMEOUT_MS);
    try {
      socket.setOption(StandardSocketOptions.TCP_NODELAY, true);
    } catch (IOException | UnsupportedOperationException ignored) {
      var unused = ignored;
    }
    var rbc = Channels.newChannel(in);
    var wbc = new FlushingWritableChannel(out);
    PtyWire.handshake(rbc, wbc);
    if (!(PtyWire.read(rbc, TICKET_FRAME_LIMIT) instanceof PtyMessage.Hello(var presented))) {
      return;
    }
    bridgeTicket(
        presented,
        in,
        out,
        wbc,
        () -> {
          try {
            rawSocket.setSoTimeout(0);
          } catch (IOException ignored) {
            var unused = ignored;
          }
        },
        () -> closeQuietly(socket));
  }

  /**
   * Redeems {@code presented} (a single-use {@code rt-*} ticket) and bridges {@code in}/{@code out}
   * bidirectionally over {@link RunnerStreamMux} to the target runner's embedded PTY host. Shared
   * by raw TCP demuxing and the {@code /v1/terminal/ws} WebSocket tunnel.
   */
  public void bridgeTicket(
      String presented,
      InputStream in,
      OutputStream out,
      WritableByteChannel wbc,
      Runnable onAdmitted,
      Runnable closePeer)
      throws IOException {
    var ticket = redeem(presented);
    if (ticket == null) {
      PtyWire.write(wbc, new PtyMessage.Err("Invalid or expired remote terminal ticket."));
      return;
    }
    var header = new LinkedHashMap<String, Object>();
    header.put("kind", "pty");
    header.put("handle", ticket.handle());
    header.put("action", ticket.action());
    header.put("project", ticket.project());
    header.put("workspace", ticket.workspace());
    if (ticket.session() != null && !ticket.session().isBlank()) {
      header.put("session", ticket.session());
    }
    RunnerStreamMux.MultiplexedStream stream;
    try {
      stream = registry.openStream(ticket.runnerId(), header, STREAM_OPEN_TIMEOUT);
    } catch (IOException offline) {
      PtyWire.write(
          wbc,
          new PtyMessage.Err("Could not reach remote runner terminal: " + offline.getMessage()));
      return;
    }
    onAdmitted.run();
    var clientToMux =
        Thread.ofVirtual()
            .name("sail-pty-client-to-mux")
            .start(() -> pump(in, stream.outputStream(), stream, closePeer));
    try {
      pump(stream.inputStream(), out, stream, closePeer);
    } finally {
      stream.closeQuietly();
      try {
        clientToMux.join(1000);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }
  }

  private PendingTicket redeem(String token) {
    if (token == null || token.isBlank()) {
      return null;
    }
    var found = tickets.remove(token);
    if (found == null || found.expiresAt().isBefore(DateTimeUtils.now())) {
      return null;
    }
    return found;
  }

  private void pruneExpired() {
    var now = DateTimeUtils.now();
    tickets.entrySet().removeIf(entry -> entry.getValue().expiresAt().isBefore(now));
  }

  private static void pump(
      InputStream in,
      OutputStream out,
      RunnerStreamMux.MultiplexedStream stream,
      Runnable closePeer) {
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
      closePeer.run();
    }
  }

  private static void closeQuietly(SocketChannel socket) {
    try {
      socket.close();
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  /** Flushes every {@link PtyWire#write} call immediately over a buffered {@link OutputStream}. */
  private static final class FlushingWritableChannel implements WritableByteChannel {
    private final OutputStream out;
    private boolean open = true;

    FlushingWritableChannel(OutputStream out) {
      this.out = out;
    }

    @Override
    public int write(ByteBuffer src) throws IOException {
      var len = src.remaining();
      var bytes = new byte[len];
      src.get(bytes);
      out.write(bytes);
      out.flush();
      return len;
    }

    @Override
    public boolean isOpen() {
      return open;
    }

    @Override
    public void close() throws IOException {
      open = false;
      out.close();
    }
  }
}
