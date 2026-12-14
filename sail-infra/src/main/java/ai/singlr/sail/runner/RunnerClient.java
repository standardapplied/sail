/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.config.YamlUtil;
import java.io.ByteArrayOutputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.WebSocket;
import java.nio.ByteBuffer;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;
import java.util.function.IntSupplier;

/**
 * Outbound WebSocket runner client built on JDK 25 {@link HttpClient#newWebSocketBuilder()}.
 * Authenticates via {@code Authorization: Bearer} header, announces {@code hello}, dispatches
 * inbound {@code rpc.req} calls to {@link RpcHandler}, relays binary {@link RunnerStreamFrame}s,
 * and reconnects with bounded exponential backoff.
 */
public final class RunnerClient implements AutoCloseable {

  @FunctionalInterface
  public interface RpcHandler {
    Map<String, Object> handle(String method, Map<String, Object> params) throws Exception;
  }

  public record Config(
      URI endpoint,
      String token,
      String kind,
      String os,
      String arch,
      Map<String, Object> capabilities,
      Duration initialBackoff,
      Duration maxBackoff) {

    public Config {
      Objects.requireNonNull(endpoint, "endpoint");
      Objects.requireNonNull(token, "token");
      Objects.requireNonNull(kind, "kind");
      Objects.requireNonNull(os, "os");
      Objects.requireNonNull(arch, "arch");
      capabilities = capabilities == null ? Map.of() : Map.copyOf(capabilities);
      Objects.requireNonNull(initialBackoff, "initialBackoff");
      Objects.requireNonNull(maxBackoff, "maxBackoff");
    }
  }

  private final Config config;
  private final RpcHandler rpcHandler;
  private final Consumer<RunnerStreamFrame> streamHandler;
  private final IntSupplier activeComputers;
  private final HttpClient httpClient;
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private final AtomicReference<WebSocket> activeSocket = new AtomicReference<>();
  private final Object sendLock = new Object();
  private volatile Thread loopThread;

  public RunnerClient(
      Config config,
      RpcHandler rpcHandler,
      Consumer<RunnerStreamFrame> streamHandler,
      IntSupplier activeComputers) {
    this.config = Objects.requireNonNull(config, "config");
    this.rpcHandler = Objects.requireNonNull(rpcHandler, "rpcHandler");
    this.streamHandler = Objects.requireNonNull(streamHandler, "streamHandler");
    this.activeComputers = Objects.requireNonNull(activeComputers, "activeComputers");
    this.httpClient = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(10)).build();
  }

  public void startAsync() {
    this.loopThread = Thread.ofVirtual().name("sail-runner-client").start(this::runLoop);
  }

  public void runLoop() {
    this.loopThread = Thread.currentThread();
    var backoffMs = Math.max(10L, config.initialBackoff().toMillis());
    var maxMs = Math.max(backoffMs, config.maxBackoff().toMillis());
    while (!closed.get()) {
      var connected = connectOnce();
      if (closed.get()) {
        break;
      }
      if (connected) {
        backoffMs = Math.max(10L, config.initialBackoff().toMillis());
      }
      try {
        Thread.sleep(backoffMs);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        break;
      }
      backoffMs = Math.min(maxMs, backoffMs * 2L);
    }
  }

  public void sendTurnEvent(Map<String, Object> event) {
    var msg = new LinkedHashMap<String, Object>(event);
    msg.put("type", "turn.event");
    sendText(YamlUtil.dumpJson(msg));
  }

  public void sendBinary(RunnerStreamFrame frame) {
    var ws = activeSocket.get();
    if (ws == null) {
      throw new IllegalStateException("Runner client is not connected.");
    }
    synchronized (sendLock) {
      ws.sendBinary(ByteBuffer.wrap(frame.encode()), true).join();
    }
  }

  @Override
  public void close() {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    var ws = activeSocket.getAndSet(null);
    if (ws != null) {
      try {
        ws.sendClose(WebSocket.NORMAL_CLOSURE, "shutdown").get(2, TimeUnit.SECONDS);
      } catch (Exception ignored) {
        ws.abort();
      }
    }
    var thread = loopThread;
    if (thread != null) {
      thread.interrupt();
    }
    httpClient.close();
  }

  private boolean connectOnce() {
    var disconnected = new CountDownLatch(1);
    var listener = new FrameListener(disconnected);
    WebSocket ws;
    try {
      ws =
          httpClient
              .newWebSocketBuilder()
              .header("Authorization", "Bearer " + config.token())
              .connectTimeout(Duration.ofSeconds(10))
              .buildAsync(config.endpoint(), listener)
              .join();
    } catch (Exception e) {
      return false;
    }
    activeSocket.set(ws);
    try {
      sendHello(ws);
      disconnected.await();
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      ws.abort();
    } catch (Exception ignored) {
      ws.abort();
      return false;
    } finally {
      activeSocket.compareAndSet(ws, null);
    }
    return true;
  }

  private void sendHello(WebSocket ws) {
    var hello = new LinkedHashMap<String, Object>();
    hello.put("type", "hello");
    hello.put("kind", config.kind());
    hello.put("os", config.os());
    hello.put("arch", config.arch());
    hello.put("capabilities", config.capabilities());
    hello.put("active_computers", activeComputers.getAsInt());
    synchronized (sendLock) {
      ws.sendText(YamlUtil.dumpJson(hello), true).join();
    }
  }

  private void sendText(String json) {
    var ws = activeSocket.get();
    if (ws == null) {
      return;
    }
    synchronized (sendLock) {
      ws.sendText(json, true).join();
    }
  }

  @SuppressWarnings("unchecked")
  private void handleInboundText(String text) {
    var message = YamlUtil.parseJsonLine(text, WebSocketCodec.MAX_FRAME_BYTES);
    if (!"rpc.req".equals(message.get("type"))) {
      return;
    }
    var reqId = message.get("id") instanceof String value ? value : "";
    var method = message.get("method") instanceof String value ? value : "";
    var params =
        message.get("params") instanceof Map<?, ?> map
            ? (Map<String, Object>) map
            : Map.<String, Object>of();
    Thread.ofVirtual().name("sail-runner-rpc").start(() -> executeRpc(reqId, method, params));
  }

  private void executeRpc(String reqId, String method, Map<String, Object> params) {
    var response = new LinkedHashMap<String, Object>();
    response.put("type", "rpc.res");
    response.put("id", reqId);
    try {
      var result = rpcHandler.handle(method, params);
      response.put("ok", true);
      response.put("result", result == null ? Map.of() : result);
    } catch (Exception e) {
      response.put("ok", false);
      response.put("error", e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage());
    }
    try {
      sendText(YamlUtil.dumpJson(response));
    } catch (Exception ignored) {
      var unused = ignored;
    }
  }

  private final class FrameListener implements WebSocket.Listener {

    private final CountDownLatch disconnected;
    private final StringBuilder textBuffer = new StringBuilder();
    private final ByteArrayOutputStream binaryBuffer = new ByteArrayOutputStream();

    private FrameListener(CountDownLatch disconnected) {
      this.disconnected = disconnected;
    }

    @Override
    public void onOpen(WebSocket webSocket) {
      webSocket.request(1);
    }

    @Override
    public CompletionStage<?> onText(WebSocket webSocket, CharSequence data, boolean last) {
      if (textBuffer.length() + data.length() > WebSocketCodec.MAX_FRAME_BYTES) {
        textBuffer.setLength(0);
        webSocket.abort();
        disconnected.countDown();
        return CompletableFuture.completedFuture(null);
      }
      textBuffer.append(data);
      if (last) {
        var complete = textBuffer.toString();
        textBuffer.setLength(0);
        try {
          handleInboundText(complete);
        } catch (RuntimeException malformed) {
          webSocket.abort();
          disconnected.countDown();
          return CompletableFuture.completedFuture(null);
        }
      }
      webSocket.request(1);
      return CompletableFuture.completedFuture(null);
    }

    @Override
    public CompletionStage<?> onBinary(WebSocket webSocket, ByteBuffer data, boolean last) {
      var remaining = data.remaining();
      if (binaryBuffer.size() + remaining > WebSocketCodec.MAX_FRAME_BYTES) {
        binaryBuffer.reset();
        webSocket.abort();
        disconnected.countDown();
        return CompletableFuture.completedFuture(null);
      }
      var chunk = new byte[remaining];
      data.get(chunk);
      binaryBuffer.writeBytes(chunk);
      if (last) {
        var complete = binaryBuffer.toByteArray();
        binaryBuffer.reset();
        try {
          streamHandler.accept(RunnerStreamFrame.decode(complete));
        } catch (RuntimeException malformed) {
          webSocket.abort();
          disconnected.countDown();
          return CompletableFuture.completedFuture(null);
        }
      }
      webSocket.request(1);
      return CompletableFuture.completedFuture(null);
    }

    @Override
    public CompletionStage<?> onClose(WebSocket webSocket, int statusCode, String reason) {
      disconnected.countDown();
      return CompletableFuture.completedFuture(null);
    }

    @Override
    public void onError(WebSocket webSocket, Throwable error) {
      disconnected.countDown();
    }
  }
}
