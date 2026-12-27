/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.CompanySocketMount;
import ai.singlr.sail.engine.ContainerSailBinary;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.io.OutputStreamWriter;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.Channels;
import java.nio.channels.ClosedChannelException;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Semaphore;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Worker-side local {@code AF_UNIX} proxy for {@code SAIL_COMPANY_SOCKET}. Binds a scoped
 * per-session Unix socket (mounted into the container at {@code /var/lib/sail/co} on {@code
 * cloud_incus}, or under a {@code 0700} private directory on {@code personal_mac}) and forwards
 * each bounded JSON line over the authenticated runner tunnel to the control plane via reverse RPC
 * {@code company.call}. Zero SaaS OAuth tokens, {@code http_api} secrets, or DB access ever touch
 * the worker.
 */
public final class RemoteCompanySocketProxy implements AutoCloseable {

  /** Reverse RPC invoker sending {@code company.call} back to the control plane. */
  @FunctionalInterface
  public interface ReverseCaller {
    CompletableFuture<Map<String, Object>> call(
        String method, Map<String, Object> params, Duration timeout);
  }

  private static final int MAX_REQUEST_BYTES =
      ai.singlr.sail.mainloop.SailCompanySocket.MAX_REQUEST_BYTES;
  private static final int MAX_CONCURRENT_CONNS = 32;
  private static final Duration CALL_TIMEOUT = Duration.ofSeconds(35);
  private static final Duration EXTENDED_CALL_TIMEOUT = Duration.ofSeconds(135);

  private record ActiveProxy(
      String sessionId,
      String threadId,
      String injectedPath,
      Path hostSocketPath,
      ServerSocketChannel server,
      Set<SocketChannel> clients,
      AtomicBoolean closed) {

    void closeQuietly() {
      if (!closed.compareAndSet(false, true)) {
        return;
      }
      try {
        server.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
      for (var client : clients) {
        try {
          client.close();
        } catch (IOException ignored) {
          var unused = ignored;
        }
      }
      clients.clear();
      try {
        Files.deleteIfExists(hostSocketPath);
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
  }

  private final RunnerStore.Kind kind;
  private final ShellExec shell;
  private final Path locksDir;
  private final Path hostRoot;
  private final ReverseCaller caller;
  private final ConcurrentHashMap<String, ActiveProxy> bySession = new ConcurrentHashMap<>();
  private final Semaphore connPermits = new Semaphore(MAX_CONCURRENT_CONNS);
  private final AtomicBoolean closed = new AtomicBoolean(false);

  public RemoteCompanySocketProxy(
      RunnerStore.Kind kind, ShellExec shell, Path locksDir, Path hostRoot, ReverseCaller caller) {
    this.kind = Objects.requireNonNull(kind, "kind");
    this.shell = shell;
    this.locksDir = Objects.requireNonNull(locksDir, "locksDir");
    this.hostRoot = Objects.requireNonNull(hostRoot, "hostRoot");
    this.caller = Objects.requireNonNull(caller, "caller");
  }

  /**
   * Opens a per-session Unix socket proxy and returns the {@code SAIL_COMPANY_SOCKET} path to
   * inject into the harness environment.
   */
  public String openSession(String sessionId, String threadId, String project, String workspace)
      throws Exception {
    if (closed.get() || Strings.isBlank(sessionId) || Strings.isBlank(threadId)) {
      return null;
    }
    closeSession(sessionId);
    Path hostSocket;
    String injectedPath;
    boolean containerVisible;
    if (kind == RunnerStore.Kind.CLOUD_INCUS) {
      var instance = IncusRunnerCli.instanceName(project, workspace);
      var hostDir = CompanySocketMount.ensureAttached(shell, locksDir, hostRoot, instance);
      ContainerSailBinary.syncAllQuietly(shell, instance);
      hostSocket = hostDir.resolve(CompanySocketMount.socketFileName(sessionId));
      injectedPath = CompanySocketMount.containerSocketPath(sessionId);
      containerVisible = true;
    } else {
      PrivateDirectory.ensure(hostRoot);
      hostSocket = hostRoot.resolve(CompanySocketMount.socketFileName(sessionId));
      injectedPath = hostSocket.toString();
      containerVisible = false;
    }
    Files.deleteIfExists(hostSocket);
    var server = ServerSocketChannel.open(StandardProtocolFamily.UNIX);
    try {
      server.bind(UnixDomainSocketAddress.of(hostSocket));
      UnixSocketLines.setSocketPermissions(hostSocket, containerVisible);
    } catch (IOException | RuntimeException e) {
      try {
        server.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
      Files.deleteIfExists(hostSocket);
      throw e;
    }
    var proxy =
        new ActiveProxy(
            sessionId,
            threadId,
            injectedPath,
            hostSocket,
            server,
            ConcurrentHashMap.newKeySet(),
            new AtomicBoolean(false));
    bySession.put(sessionId, proxy);
    if (closed.get()) {
      bySession.remove(sessionId, proxy);
      proxy.closeQuietly();
      return null;
    }
    Thread.ofVirtual().name("sail-remote-co-accept").start(() -> acceptLoop(proxy));
    return injectedPath;
  }

  /** Returns the injected {@code SAIL_COMPANY_SOCKET} path for an active {@code sessionId}. */
  public String socketPathFor(String sessionId) {
    if (sessionId == null) {
      return null;
    }
    var proxy = bySession.get(sessionId);
    return proxy == null || proxy.closed().get() ? null : proxy.injectedPath();
  }

  public void closeSession(String sessionId) {
    if (sessionId == null) {
      return;
    }
    var removed = bySession.remove(sessionId);
    if (removed != null) {
      removed.closeQuietly();
    }
  }

  @Override
  public void close() {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    for (var id : java.util.List.copyOf(bySession.keySet())) {
      closeSession(id);
    }
  }

  private void acceptLoop(ActiveProxy proxy) {
    while (!proxy.closed().get() && !closed.get()) {
      try {
        var client = proxy.server().accept();
        if (client == null) {
          continue;
        }
        if (!connPermits.tryAcquire()) {
          client.close();
          continue;
        }
        Thread.ofVirtual().name("sail-remote-co-conn").start(() -> handleClient(proxy, client));
      } catch (ClosedChannelException e) {
        break;
      } catch (IOException e) {
        if (proxy.closed().get() || closed.get()) {
          break;
        }
      }
    }
  }

  private void handleClient(ActiveProxy proxy, SocketChannel client) {
    proxy.clients().add(client);
    try (client) {
      var in = Channels.newInputStream(client);
      var writer = new OutputStreamWriter(Channels.newOutputStream(client), StandardCharsets.UTF_8);
      try {
        var line = UnixSocketLines.readBoundedLine(in, MAX_REQUEST_BYTES);
        if (line == null || line.isBlank()) {
          return;
        }
        var timeout =
            ai.singlr.sail.mainloop.CompanySocketClient.isLongRunningRequest(line)
                ? EXTENDED_CALL_TIMEOUT
                : CALL_TIMEOUT;
        var res =
            caller
                .call(
                    "company.call",
                    Map.of(
                        "thread_id",
                        proxy.threadId(),
                        "session_id",
                        proxy.sessionId(),
                        "request",
                        line),
                    timeout)
                .get();
        var responseJson =
            res.get("response") instanceof String text && !text.isBlank()
                ? text
                : YamlUtil.dumpJson(
                    Map.of("ok", false, "error", "Empty control-plane company response."));
        writer.write(responseJson);
        writer.write('\n');
        writer.flush();
      } catch (Exception e) {
        if (e instanceof InterruptedException) {
          Thread.currentThread().interrupt();
        }
        try {
          var msg = e.getMessage() == null ? "Company socket proxy error." : e.getMessage();
          writer.write(YamlUtil.dumpJson(Map.of("ok", false, "error", msg)));
          writer.write('\n');
          writer.flush();
        } catch (IOException ignored) {
          var unused = ignored;
        }
      }
    } catch (IOException ignored) {
      var unused = ignored;
    } finally {
      proxy.clients().remove(client);
      connPermits.release();
    }
  }
}
