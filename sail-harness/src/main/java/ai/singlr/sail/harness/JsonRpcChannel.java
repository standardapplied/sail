/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.harness.CodexAppServerClient.Handlers;
import ai.singlr.sail.harness.CodexAppServerClient.Options;
import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound;
import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound.Notification;
import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound.Response;
import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound.ServerRequest;
import java.io.IOException;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Consumer;

/**
 * Correlates JSON-RPC 2.0 requests and responses, dispatches inbound notifications and server
 * requests safely, and propagates terminal stream errors without hanging callers.
 */
final class JsonRpcChannel implements AutoCloseable {

  private final Options options;
  private final Handlers handlers;
  private final AppServerProcess transport;
  private final AtomicLong nextId = new AtomicLong(1L);
  private final Map<String, CompletableFuture<Response>> pending = new ConcurrentHashMap<>();
  private volatile IOException terminalCause;

  private JsonRpcChannel(Options options, Handlers handlers, Map<String, String> inheritedEnv)
      throws IOException {
    this.options = options;
    this.handlers = handlers;
    this.transport = new AppServerProcess(options, inheritedEnv);
  }

  static JsonRpcChannel start(Options options, Handlers handlers, Map<String, String> inheritedEnv)
      throws IOException {
    var channel = new JsonRpcChannel(options, handlers, inheritedEnv);
    channel.transport.start(
        channel::dispatchLine,
        channel::notifyError,
        () -> channel.terminate(new IOException("codex app-server closed stdout")));
    return channel;
  }

  String allocateId() {
    return String.valueOf(nextId.getAndIncrement());
  }

  Response request(String id, String payload) throws IOException, InterruptedException {
    if (transport.isReaderThread()) {
      throw new IllegalStateException(
          "Cannot send blocking JSON-RPC request from the CodexAppServer reader thread");
    }
    var ended = terminalCause;
    if (ended != null || transport.isClosed()) {
      throw ended != null ? ended : new IOException("CodexAppServerClient is closed");
    }
    var future = new CompletableFuture<Response>();
    pending.put(id, future);
    ended = terminalCause;
    if (ended != null) {
      pending.remove(id, future);
      throw ended;
    }
    try {
      transport.writeLine(payload);
      return future.get(options.requestTimeout().toMillis(), TimeUnit.MILLISECONDS);
    } catch (TimeoutException e) {
      throw new IOException("Timed out waiting for codex app-server response to id=" + id, e);
    } catch (ExecutionException e) {
      if (e.getCause() instanceof IOException io) {
        throw io;
      }
      throw new IOException("codex app-server request failed for id=" + id, e.getCause());
    } finally {
      pending.remove(id, future);
    }
  }

  void writeLine(String line) throws IOException {
    transport.writeLine(line);
  }

  boolean isAlive() {
    return transport.isAlive();
  }

  @Override
  public void close() {
    terminate(new IOException("CodexAppServerClient closed"));
    transport.close();
  }

  private void dispatchLine(String line) {
    Inbound inbound;
    try {
      inbound = CodexAppServerProtocol.parseLine(line, options.maxLineChars());
    } catch (IllegalArgumentException | StackOverflowError malformed) {
      notifyError(malformed);
      return;
    }
    switch (inbound) {
      case Response response -> handleResponse(response);
      case Notification notification -> invokeSafely(handlers.onNotification(), notification);
      case ServerRequest request -> handleServerRequest(request);
    }
  }

  private void handleResponse(Response response) {
    if (response.id() == null) {
      if (response.isError()) {
        notifyError(
            new IOException(
                "JSON-RPC error (" + response.error().code() + "): " + response.error().message()));
      }
      return;
    }
    var waiter = pending.remove(response.id());
    if (waiter != null) {
      waiter.complete(response);
    }
  }

  private void handleServerRequest(ServerRequest request) {
    if (handlers.onServerRequest() != null) {
      invokeSafely(handlers.onServerRequest(), request);
      return;
    }
    try {
      transport.writeLine(
          CodexAppServerProtocol.errorResponse(
              request.rawId(),
              CodexAppServerProtocol.METHOD_NOT_FOUND,
              "No handler registered for " + request.method()));
    } catch (IOException e) {
      notifyError(e);
    }
  }

  private <T> void invokeSafely(Consumer<T> callback, T value) {
    if (callback == null) {
      return;
    }
    try {
      callback.accept(value);
    } catch (RuntimeException e) {
      notifyError(e);
    }
  }

  private void notifyError(Throwable error) {
    if (handlers.onError() == null) {
      return;
    }
    try {
      handlers.onError().accept(error);
    } catch (RuntimeException ignored) {
      return;
    }
  }

  private void terminate(IOException cause) {
    if (terminalCause == null) {
      terminalCause = cause;
    }
    var effective = terminalCause;
    for (var entry : pending.entrySet()) {
      if (pending.remove(entry.getKey(), entry.getValue())) {
        entry.getValue().completeExceptionally(effective);
      }
    }
  }
}
