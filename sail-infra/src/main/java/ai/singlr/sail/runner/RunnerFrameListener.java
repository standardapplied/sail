/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.config.YamlUtil;
import java.io.ByteArrayOutputStream;
import java.net.http.WebSocket;
import java.nio.ByteBuffer;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.CountDownLatch;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import java.util.function.Predicate;

/**
 * Bounded WebSocket frame accumulator for {@link RunnerClient}: reassembles fragmented text and
 * binary messages up to {@link WebSocketCodec#MAX_FRAME_BYTES} and aborts on malformed or oversized
 * frames.
 */
final class RunnerFrameListener implements WebSocket.Listener {

  private final Predicate<WebSocket> onOpen;
  private final CountDownLatch disconnected;
  private final BiConsumer<WebSocket, String> onTextMessage;
  private final Consumer<RunnerStreamFrame> onStreamFrame;
  private final StringBuilder textBuffer = new StringBuilder();
  private final ByteArrayOutputStream binaryBuffer = new ByteArrayOutputStream();

  RunnerFrameListener(
      Predicate<WebSocket> onOpen,
      CountDownLatch disconnected,
      BiConsumer<WebSocket, String> onTextMessage,
      Consumer<RunnerStreamFrame> onStreamFrame) {
    this.onOpen = onOpen;
    this.disconnected = disconnected;
    this.onTextMessage = onTextMessage;
    this.onStreamFrame = onStreamFrame;
  }

  @Override
  public void onOpen(WebSocket webSocket) {
    if (!onOpen.test(webSocket)) {
      webSocket.abort();
      disconnected.countDown();
      return;
    }
    webSocket.request(1);
  }

  @Override
  public CompletionStage<?> onText(WebSocket webSocket, CharSequence data, boolean last) {
    if (textBuffer.length() + data.length() > WebSocketCodec.MAX_FRAME_BYTES) {
      textBuffer.setLength(0);
      return abort(webSocket);
    }
    textBuffer.append(data);
    if (last) {
      var complete = textBuffer.toString();
      textBuffer.setLength(0);
      try {
        onTextMessage.accept(webSocket, complete);
      } catch (RuntimeException malformed) {
        return abort(webSocket);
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
      return abort(webSocket);
    }
    var chunk = new byte[remaining];
    data.get(chunk);
    binaryBuffer.writeBytes(chunk);
    if (last) {
      var complete = binaryBuffer.toByteArray();
      binaryBuffer.reset();
      try {
        onStreamFrame.accept(RunnerStreamFrame.decode(complete));
      } catch (RuntimeException malformed) {
        return abort(webSocket);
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

  private CompletionStage<?> abort(WebSocket webSocket) {
    webSocket.abort();
    disconnected.countDown();
    return CompletableFuture.completedFuture(null);
  }

  @SuppressWarnings("unchecked")
  static void dispatchInboundText(
      String text,
      RunnerClient.RpcHandler handler,
      Consumer<Map<String, Object>> onRpcResponse,
      Consumer<String> sendResponse) {
    var message = YamlUtil.parseJsonLine(text, WebSocketCodec.MAX_FRAME_BYTES);
    var type = message.get("type");
    if ("rpc.res".equals(type)) {
      onRpcResponse.accept(message);
      return;
    }
    if (!"rpc.req".equals(type)) {
      return;
    }
    var reqId = message.get("id") instanceof String value ? value : "";
    var method = message.get("method") instanceof String value ? value : "";
    var params =
        message.get("params") instanceof Map<?, ?> map
            ? (Map<String, Object>) map
            : Map.<String, Object>of();
    Thread.ofVirtual()
        .name("sail-runner-rpc")
        .start(() -> executeRpc(reqId, method, params, handler, sendResponse));
  }

  private static void executeRpc(
      String reqId,
      String method,
      Map<String, Object> params,
      RunnerClient.RpcHandler handler,
      Consumer<String> sendResponse) {
    var response = new LinkedHashMap<String, Object>();
    response.put("type", "rpc.res");
    response.put("id", reqId);
    try {
      var result = handler.handle(method, params);
      response.put("ok", true);
      response.put("result", result == null ? Map.of() : result);
    } catch (Exception e) {
      response.put("ok", false);
      response.put("error", e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage());
    }
    sendResponse.accept(YamlUtil.dumpJson(response));
  }
}
