/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.Condition;
import java.util.concurrent.locks.ReentrantLock;

/**
 * Credit-based flow-controlled binary stream multiplexer built atop {@link RunnerStreamFrame}.
 * Shared identically by the control plane (initiator, odd stream IDs) and runner workers (acceptor,
 * even stream IDs) to tunnel Portal HTTP streams and {@code SAILPT10} terminal/files TCP streams
 * over the existing outbound runner WebSocket.
 */
public final class RunnerStreamMux {

  public static final int INITIAL_WINDOW = 256 * 1024;
  public static final int WINDOW_UPDATE_THRESHOLD = 64 * 1024;
  public static final int MAX_CHUNK_BYTES = 32 * 1024;
  public static final int MAX_OPEN_HEADER_BYTES = 8 * 1024;
  public static final int MAX_STREAMS = 128;
  private static final int MAX_CLOSE_REASON_BYTES = 256;
  private static final byte[] EOF_SENTINEL = new byte[0];

  /**
   * Outbound frame sink wired to either {@link RunnerSession#sendBinary} or {@link RunnerClient}.
   */
  @FunctionalInterface
  public interface FrameSender {
    void send(RunnerStreamFrame frame) throws IOException;
  }

  /** Handler invoked on the accepting side when the peer sends an {@code OPEN} frame. */
  @FunctionalInterface
  public interface OpenHandler {
    void onOpen(Map<String, Object> header, MultiplexedStream stream) throws Exception;
  }

  private final FrameSender sender;
  private final OpenHandler openHandler;
  private final boolean initiator;
  private final AtomicInteger nextStreamId;
  private final ConcurrentHashMap<Integer, MultiplexedStream> streams = new ConcurrentHashMap<>();
  private final AtomicBoolean closed = new AtomicBoolean(false);

  public RunnerStreamMux(boolean initiator, FrameSender sender, OpenHandler openHandler) {
    this.initiator = initiator;
    this.sender = Objects.requireNonNull(sender, "sender");
    this.openHandler = openHandler;
    this.nextStreamId = new AtomicInteger(initiator ? 1 : 2);
  }

  /**
   * Opens a new logical stream with the given JSON {@code header} and waits up to {@code timeout}
   * for the peer's {@code OPENED} acknowledgement.
   */
  public MultiplexedStream open(Map<String, Object> header, Duration timeout) throws IOException {
    Objects.requireNonNull(header, "header");
    Objects.requireNonNull(timeout, "timeout");
    if (closed.get()) {
      throw new IOException("Runner stream multiplexer is closed.");
    }
    if (streams.size() >= MAX_STREAMS) {
      throw new IOException("Runner stream limit reached (" + MAX_STREAMS + ").");
    }
    var payload = YamlUtil.dumpJson(header).getBytes(StandardCharsets.UTF_8);
    if (payload.length > MAX_OPEN_HEADER_BYTES) {
      throw new IllegalArgumentException(
          "Runner stream OPEN header exceeds " + MAX_OPEN_HEADER_BYTES + " bytes.");
    }
    var streamId = allocateStreamId();
    var stream = new MultiplexedStream(this, streamId, true, false);
    if (streams.putIfAbsent(streamId, stream) != null) {
      throw new IOException("Duplicate stream ID allocated: " + streamId);
    }
    if (closed.get()) {
      streams.remove(streamId, stream);
      stream.terminateLocal("mux-closed");
      throw new IOException("Runner stream multiplexer is closed.");
    }
    try {
      sender.send(new RunnerStreamFrame(RunnerStreamFrame.Op.OPEN, streamId, payload));
    } catch (IOException | RuntimeException e) {
      streams.remove(streamId, stream);
      stream.terminateLocal("open-send-failed");
      throw e instanceof IOException io ? io : new IOException("Failed to open runner stream.", e);
    }
    try {
      stream.awaitOpened(timeout);
      return stream;
    } catch (IOException e) {
      stream.closeQuietly();
      throw e;
    }
  }

  /** Dispatches an inbound {@link RunnerStreamFrame} received over the WebSocket. */
  public void onFrame(RunnerStreamFrame frame) {
    Objects.requireNonNull(frame, "frame");
    switch (frame.op()) {
      case OPEN -> handleOpen(frame);
      case OPENED -> handleOpened(frame);
      case DATA -> handleData(frame);
      case WINDOW -> handleWindow(frame);
      case CLOSE -> handleClose(frame);
    }
  }

  /** Immediately tears down all open streams (called when the WebSocket disconnects or closes). */
  public void closeAll(String reason) {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    var effectiveReason = reason == null || reason.isBlank() ? "disconnected" : reason;
    for (var entry : streams.entrySet()) {
      if (streams.remove(entry.getKey(), entry.getValue())) {
        entry.getValue().terminateLocal(effectiveReason);
      }
    }
  }

  public int openStreamCount() {
    return streams.size();
  }

  private int allocateStreamId() {
    while (true) {
      var id = nextStreamId.getAndAdd(2);
      if (id > 0 && !streams.containsKey(id)) {
        return id;
      }
      if (id <= 0) {
        nextStreamId.compareAndSet(id + 2, initiator ? 1 : 2);
      }
    }
  }

  private void handleOpen(RunnerStreamFrame frame) {
    var streamId = frame.streamId();
    if (closed.get() || openHandler == null) {
      sendOpenedError(streamId, "Streams are not accepted on this endpoint.");
      return;
    }
    var peerParityOk = initiator ? (streamId & 1) == 0 : (streamId & 1) == 1;
    if (streamId <= 0 || !peerParityOk || streams.size() >= MAX_STREAMS) {
      sendOpenedError(streamId, "Runner stream limit reached or invalid stream id.");
      return;
    }
    var raw = frame.payload();
    if (raw.length > MAX_OPEN_HEADER_BYTES) {
      sendOpenedError(streamId, "Stream OPEN header exceeds size limit.");
      return;
    }
    Map<String, Object> header;
    try {
      header =
          YamlUtil.parseJsonLine(new String(raw, StandardCharsets.UTF_8), MAX_OPEN_HEADER_BYTES);
    } catch (RuntimeException e) {
      sendOpenedError(streamId, "Invalid stream OPEN header.");
      return;
    }
    var stream = new MultiplexedStream(this, streamId, false, true);
    if (streams.putIfAbsent(streamId, stream) != null) {
      sendOpenedError(streamId, "Stream ID already in use.");
      return;
    }
    Thread.ofVirtual()
        .name("sail-runner-stream-open")
        .start(() -> acceptInboundStream(streamId, header, stream));
  }

  private void acceptInboundStream(
      int streamId, Map<String, Object> header, MultiplexedStream stream) {
    stream.beginInboundAccept();
    try {
      openHandler.onOpen(header, stream);
      stream.markInboundOpenAccepted();
    } catch (Throwable t) {
      streams.remove(streamId, stream);
      var msg =
          t.getMessage() == null || t.getMessage().isBlank()
              ? t.getClass().getSimpleName()
              : t.getMessage();
      stream.markInboundOpenRejected(msg);
      if (t instanceof Error err) {
        throw err;
      }
    }
  }

  private void handleOpened(RunnerStreamFrame frame) {
    var stream = streams.get(frame.streamId());
    if (stream == null) {
      return;
    }
    var raw = frame.payload();
    if (raw.length == 0) {
      stream.completeOpened(null);
      return;
    }
    try {
      var map =
          YamlUtil.parseJsonLine(new String(raw, StandardCharsets.UTF_8), MAX_OPEN_HEADER_BYTES);
      if (Boolean.FALSE.equals(map.get("ok"))) {
        var error = map.get("error") instanceof String text ? text : "Stream rejected by peer.";
        streams.remove(frame.streamId(), stream);
        stream.completeOpened(error);
        stream.terminateLocal(error);
      } else {
        stream.completeOpened(null);
      }
    } catch (RuntimeException e) {
      streams.remove(frame.streamId(), stream);
      stream.completeOpened("Malformed OPENED frame from peer.");
      stream.terminateLocal("malformed-opened");
    }
  }

  private void handleData(RunnerStreamFrame frame) {
    var stream = streams.get(frame.streamId());
    if (stream == null) {
      return;
    }
    var payload = frame.payloadCopy();
    if (payload.length == 0) {
      return;
    }
    if (!stream.offerInbound(payload)) {
      streams.remove(frame.streamId(), stream);
      stream.terminateLocal("receive-window-exceeded");
      sendCloseQuietly(frame.streamId(), "receive-window-exceeded");
    }
  }

  private void handleWindow(RunnerStreamFrame frame) {
    var stream = streams.get(frame.streamId());
    if (stream == null) {
      return;
    }
    var raw = frame.payload();
    if (raw.length != 4) {
      return;
    }
    var delta = ByteBuffer.wrap(raw).getInt();
    if (delta > 0) {
      stream.addSendWindow(delta);
    }
  }

  private void handleClose(RunnerStreamFrame frame) {
    var stream = streams.remove(frame.streamId());
    if (stream == null) {
      return;
    }
    var raw = frame.payload();
    var reason =
        raw.length == 0
            ? "peer-closed"
            : new String(
                raw, 0, Math.min(raw.length, MAX_CLOSE_REASON_BYTES), StandardCharsets.UTF_8);
    stream.terminateFromPeer(reason);
  }

  private void sendOpenedOk(int streamId) {
    if (closed.get()) {
      return;
    }
    var body = YamlUtil.dumpJson(Map.of("ok", true)).getBytes(StandardCharsets.UTF_8);
    sendFrameQuietly(new RunnerStreamFrame(RunnerStreamFrame.Op.OPENED, streamId, body));
  }

  private void sendOpenedError(int streamId, String error) {
    if (closed.get()) {
      return;
    }
    var payload = new LinkedHashMap<String, Object>();
    payload.put("ok", false);
    payload.put("error", error == null ? "stream-rejected" : error);
    var body = YamlUtil.dumpJson(payload).getBytes(StandardCharsets.UTF_8);
    sendFrameQuietly(new RunnerStreamFrame(RunnerStreamFrame.Op.OPENED, streamId, body));
  }

  void sendData(int streamId, byte[] chunk) throws IOException {
    if (closed.get()) {
      throw new IOException("Runner stream multiplexer is closed.");
    }
    sender.send(new RunnerStreamFrame(RunnerStreamFrame.Op.DATA, streamId, chunk));
  }

  void sendWindowUpdate(int streamId, int bytes) {
    if (closed.get() || bytes <= 0) {
      return;
    }
    var payload = ByteBuffer.allocate(4).putInt(bytes).array();
    sendFrameQuietly(new RunnerStreamFrame(RunnerStreamFrame.Op.WINDOW, streamId, payload));
  }

  void closeStream(int streamId, MultiplexedStream stream, String reason) {
    streams.remove(streamId, stream);
    sendCloseQuietly(streamId, reason);
  }

  private void sendCloseQuietly(int streamId, String reason) {
    if (closed.get()) {
      return;
    }
    var bytes =
        reason == null || reason.isBlank() ? new byte[0] : reason.getBytes(StandardCharsets.UTF_8);
    if (bytes.length > MAX_CLOSE_REASON_BYTES) {
      bytes = Arrays.copyOf(bytes, MAX_CLOSE_REASON_BYTES);
    }
    sendFrameQuietly(new RunnerStreamFrame(RunnerStreamFrame.Op.CLOSE, streamId, bytes));
  }

  private void sendFrameQuietly(RunnerStreamFrame frame) {
    try {
      sender.send(frame);
    } catch (IOException | RuntimeException ignored) {
      var unused = ignored;
    }
  }

  /** One bidirectional byte stream multiplexed over a runner tunnel. */
  public static final class MultiplexedStream implements AutoCloseable {

    private final RunnerStreamMux mux;
    private final int streamId;
    private final CompletableFuture<Void> openedFuture = new CompletableFuture<>();
    private final LinkedBlockingQueue<byte[]> inbound = new LinkedBlockingQueue<>();
    private final AtomicInteger bufferedInboundBytes = new AtomicInteger(0);
    private final AtomicInteger unackedReadBytes = new AtomicInteger(0);
    private final ReentrantLock sendLock = new ReentrantLock();
    private final Condition windowAvailable = sendLock.newCondition();
    private final AtomicBoolean closed = new AtomicBoolean(false);
    private int sendWindow = INITIAL_WINDOW;
    private volatile String closeReason;

    private enum OpenSendState {
      PENDING,
      SENDING,
      READY
    }

    private final Object openOrderLock = new Object();
    private volatile OpenSendState openSendState;
    private String deferredCloseReason;
    private volatile Thread inboundAcceptThread;
    private final InputStream input;
    private final OutputStream output;

    MultiplexedStream(
        RunnerStreamMux mux, int streamId, boolean waitForOpened, boolean waitForOutboundOpen) {
      this.mux = mux;
      this.streamId = streamId;
      this.openSendState = waitForOutboundOpen ? OpenSendState.PENDING : OpenSendState.READY;
      if (!waitForOpened) {
        this.openedFuture.complete(null);
      }
      this.input = new MuxInputStream();
      this.output = new MuxOutputStream();
    }

    void beginInboundAccept() {
      this.inboundAcceptThread = Thread.currentThread();
    }

    void markInboundOpenAccepted() {
      synchronized (openOrderLock) {
        inboundAcceptThread = null;
        if (openSendState != OpenSendState.PENDING) {
          return;
        }
        openSendState = OpenSendState.SENDING;
      }
      String deferred = null;
      try {
        mux.sendOpenedOk(streamId);
      } finally {
        synchronized (openOrderLock) {
          openSendState = OpenSendState.READY;
          deferred = deferredCloseReason;
          deferredCloseReason = null;
          openOrderLock.notifyAll();
        }
      }
      if (deferred != null) {
        mux.closeStream(streamId, this, deferred);
      }
    }

    void markInboundOpenRejected(String msg) {
      boolean shouldSendError;
      synchronized (openOrderLock) {
        inboundAcceptThread = null;
        if (openSendState == OpenSendState.PENDING) {
          openSendState = OpenSendState.SENDING;
          deferredCloseReason = null;
          shouldSendError = true;
        } else {
          shouldSendError = false;
        }
      }
      if (shouldSendError) {
        terminateLocal(msg);
        try {
          mux.sendOpenedError(streamId, msg);
        } finally {
          synchronized (openOrderLock) {
            openSendState = OpenSendState.READY;
            deferredCloseReason = null;
            openOrderLock.notifyAll();
          }
        }
      } else {
        terminate(msg, true);
      }
    }

    private void awaitOutboundOpenReady() throws IOException {
      if (openSendState == OpenSendState.READY) {
        return;
      }
      if (Thread.currentThread() == inboundAcceptThread) {
        markInboundOpenAccepted();
        return;
      }
      synchronized (openOrderLock) {
        while (openSendState != OpenSendState.READY && !closed.get()) {
          try {
            openOrderLock.wait();
          } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IOException("Interrupted waiting for inbound stream open handshake.", e);
          }
        }
      }
    }

    public int streamId() {
      return streamId;
    }

    public InputStream inputStream() {
      return input;
    }

    public OutputStream outputStream() {
      return output;
    }

    public boolean isClosed() {
      return closed.get();
    }

    void awaitOpened(Duration timeout) throws IOException {
      try {
        openedFuture.get(timeout.toMillis(), TimeUnit.MILLISECONDS);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        throw new IOException("Interrupted waiting for runner stream open.", e);
      } catch (Exception e) {
        var cause = e.getCause() != null ? e.getCause() : e;
        throw cause instanceof IOException io
            ? io
            : new IOException(
                cause.getMessage() == null ? "Runner stream open failed." : cause.getMessage(),
                cause);
      }
    }

    void completeOpened(String error) {
      if (error == null) {
        openedFuture.complete(null);
      } else {
        openedFuture.completeExceptionally(new IOException(error));
      }
    }

    boolean offerInbound(byte[] chunk) {
      if (closed.get()) {
        return true;
      }
      var after = bufferedInboundBytes.addAndGet(chunk.length);
      if (after > INITIAL_WINDOW * 2) {
        bufferedInboundBytes.addAndGet(-chunk.length);
        return false;
      }
      inbound.offer(chunk);
      return true;
    }

    void addSendWindow(int delta) {
      sendLock.lock();
      try {
        long updated = (long) sendWindow + delta;
        sendWindow = (int) Math.min(Integer.MAX_VALUE, updated);
        windowAvailable.signalAll();
      } finally {
        sendLock.unlock();
      }
    }

    void terminateFromPeer(String reason) {
      terminate(reason, false);
    }

    void terminateLocal(String reason) {
      terminate(reason, false);
    }

    private void terminate(String reason, boolean notifyPeer) {
      if (!closed.compareAndSet(false, true)) {
        return;
      }
      this.closeReason = reason;
      if (!openedFuture.isDone()) {
        openedFuture.completeExceptionally(new IOException("Stream closed: " + reason));
      }
      inbound.offer(EOF_SENTINEL);
      sendLock.lock();
      try {
        windowAvailable.signalAll();
      } finally {
        sendLock.unlock();
      }
      if (notifyPeer) {
        var sendNow = false;
        synchronized (openOrderLock) {
          if (openSendState == OpenSendState.READY) {
            sendNow = true;
          } else {
            deferredCloseReason = reason;
            openOrderLock.notifyAll();
          }
        }
        if (sendNow) {
          mux.closeStream(streamId, this, reason);
        }
      } else {
        synchronized (openOrderLock) {
          openOrderLock.notifyAll();
        }
      }
    }

    public void closeQuietly() {
      terminate("closed", true);
    }

    @Override
    public void close() {
      terminate("closed", true);
    }

    private final class MuxInputStream extends InputStream {

      private byte[] current;
      private int offset;
      private boolean eof;

      @Override
      public int read() throws IOException {
        var single = new byte[1];
        var n = read(single, 0, 1);
        return n < 0 ? -1 : (single[0] & 0xFF);
      }

      @Override
      public int read(byte[] b, int off, int len) throws IOException {
        Objects.checkFromIndexSize(off, len, b.length);
        if (len == 0) {
          return 0;
        }
        if (eof) {
          return -1;
        }
        while (current == null || offset >= current.length) {
          byte[] next;
          try {
            next = inbound.take();
          } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IOException("Interrupted reading from runner stream.", e);
          }
          if (next == EOF_SENTINEL) {
            eof = true;
            return -1;
          }
          current = next;
          offset = 0;
        }
        var copy = Math.min(len, current.length - offset);
        System.arraycopy(current, offset, b, off, copy);
        offset += copy;
        if (offset >= current.length) {
          current = null;
          offset = 0;
        }
        bufferedInboundBytes.addAndGet(-copy);
        var unacked = unackedReadBytes.addAndGet(copy);
        if (unacked >= WINDOW_UPDATE_THRESHOLD && !closed.get()) {
          var ack = unackedReadBytes.getAndSet(0);
          if (ack > 0) {
            mux.sendWindowUpdate(streamId, ack);
          }
        }
        return copy;
      }

      @Override
      public void close() {
        MultiplexedStream.this.close();
      }
    }

    private final class MuxOutputStream extends OutputStream {

      @Override
      public void write(int b) throws IOException {
        write(new byte[] {(byte) b}, 0, 1);
      }

      @Override
      public void write(byte[] b, int off, int len) throws IOException {
        Objects.checkFromIndexSize(off, len, b.length);
        if (len == 0) {
          return;
        }
        awaitOutboundOpenReady();
        var pos = off;
        var remaining = len;
        while (remaining > 0) {
          var grant = acquireSendWindow(Math.min(remaining, MAX_CHUNK_BYTES));
          var chunk = Arrays.copyOfRange(b, pos, pos + grant);
          mux.sendData(streamId, chunk);
          pos += grant;
          remaining -= grant;
        }
      }

      private int acquireSendWindow(int desired) throws IOException {
        sendLock.lock();
        try {
          while (sendWindow <= 0 && !closed.get()) {
            try {
              windowAvailable.await();
            } catch (InterruptedException e) {
              Thread.currentThread().interrupt();
              throw new IOException("Interrupted waiting for runner stream send window.", e);
            }
          }
          if (closed.get()) {
            throw new IOException(
                "Runner stream is closed" + (closeReason == null ? "." : ": " + closeReason));
          }
          var grant = Math.min(desired, sendWindow);
          sendWindow -= grant;
          return grant;
        } finally {
          sendLock.unlock();
        }
      }

      @Override
      public void close() {
        MultiplexedStream.this.close();
      }
    }
  }
}
