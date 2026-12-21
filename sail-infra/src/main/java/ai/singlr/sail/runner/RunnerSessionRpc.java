/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Semaphore;

/**
 * Handles inbound JSON-RPC responses and bounded reverse RPC dispatch for {@link RunnerSession}.
 */
final class RunnerSessionRpc {

  @FunctionalInterface
  interface TextSender {
    void send(String json) throws IOException;
  }

  private RunnerSessionRpc() {}

  @SuppressWarnings("unchecked")
  static void dispatchReverseRpc(
      String runnerId,
      Map<String, Object> message,
      Semaphore permits,
      RunnerSession.Callbacks callbacks,
      TextSender sender) {
    var reqId = message.get("id") instanceof String value ? value : "";
    var method = message.get("method") instanceof String value ? value : "";
    var params =
        message.get("params") instanceof Map<?, ?> map
            ? (Map<String, Object>) map
            : Map.<String, Object>of();
    if (!permits.tryAcquire()) {
      sendError(sender, reqId, "Too many concurrent reverse runner RPC requests.");
      return;
    }
    Thread.ofVirtual()
        .name("sail-runner-rev-rpc")
        .start(
            () -> {
              try {
                var result = callbacks.onRpcRequest(runnerId, method, params);
                var response = new LinkedHashMap<String, Object>();
                response.put("type", "rpc.res");
                response.put("id", reqId);
                response.put("ok", true);
                response.put("result", result == null ? Map.of() : result);
                sender.send(YamlUtil.dumpJson(response));
              } catch (Exception e) {
                var msg =
                    e.getMessage() == null || e.getMessage().isBlank()
                        ? e.getClass().getSimpleName()
                        : e.getMessage();
                sendError(sender, reqId, msg);
              } finally {
                permits.release();
              }
            });
  }

  @SuppressWarnings("unchecked")
  static void completeRpc(
      ConcurrentHashMap<String, CompletableFuture<Map<String, Object>>> pending,
      Map<String, Object> message) {
    var reqId = message.get("id") instanceof String value ? value : null;
    if (reqId == null) {
      return;
    }
    var future = pending.remove(reqId);
    if (future == null) {
      return;
    }
    if (Boolean.TRUE.equals(message.get("ok"))) {
      var result =
          message.get("result") instanceof Map<?, ?> map
              ? (Map<String, Object>) map
              : Map.<String, Object>of();
      future.complete(result);
    } else {
      var error =
          message.get("error") instanceof String value ? value : "Remote runner RPC failed.";
      future.completeExceptionally(new IOException(error));
    }
  }

  private static void sendError(TextSender sender, String reqId, String error) {
    var response = new LinkedHashMap<String, Object>();
    response.put("type", "rpc.res");
    response.put("id", reqId);
    response.put("ok", false);
    response.put("error", error);
    try {
      sender.send(YamlUtil.dumpJson(response));
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }
}
