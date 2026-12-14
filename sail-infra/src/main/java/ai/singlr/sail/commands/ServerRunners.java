/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.RunnerRouter;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.engine.GracefulShutdown;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.runner.WebSocketHandshake;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.util.Optional;

/**
 * Control-plane runner subsystem boot helper for {@link ServerStartCommand}: marks stale online
 * runners offline on startup, binds the optional {@link RunnerTunnelDoor}, registers clean shutdown
 * hooks, and provides the live {@link RunnerRegistry} and {@link RunnerRouter.Tunnel}.
 */
final class ServerRunners {

  private final RunnerRegistry registry;
  private final RunnerRouter.Tunnel tunnel;
  private final Optional<String> connectUrl;

  private ServerRunners(
      RunnerRegistry registry, RunnerRouter.Tunnel tunnel, Optional<String> connectUrl) {
    this.registry = registry;
    this.tunnel = tunnel;
    this.connectUrl = connectUrl;
  }

  static ServerRunners boot(
      String host, int runnerPort, RunnerStore runners, GracefulShutdown shutdown)
      throws IOException {
    runners.markAllOffline();
    var registry = RunnerRegistry.defaultSinks(runners::markOffline);
    shutdown.register(registry::closeAll);
    Optional<String> url = Optional.empty();
    if (runnerPort > 0) {
      var bindAddress = new InetSocketAddress(host, runnerPort);
      var door = new RunnerTunnelDoor(bindAddress, runners, registry);
      door.start();
      shutdown.register(door);
      url =
          Optional.of(connectUrlFor(new InetSocketAddress(bindAddress.getAddress(), door.port())));
    }
    var advertised = url;
    var tunnel =
        new RunnerRouter.Tunnel() {
          @Override
          public void disconnect(String runnerId) {
            registry.disconnect(runnerId, "revoked");
          }

          @Override
          public Optional<String> connectUrl() {
            return advertised;
          }
        };
    return new ServerRunners(registry, tunnel, url);
  }

  RunnerRegistry registry() {
    return registry;
  }

  RunnerRouter.Tunnel tunnel() {
    return tunnel;
  }

  Optional<String> connectUrl() {
    return connectUrl;
  }

  static String connectUrlFor(InetSocketAddress bound) {
    return "ws://" + ListenConfig.hostPort(bound) + WebSocketHandshake.CONNECT_PATH;
  }
}
