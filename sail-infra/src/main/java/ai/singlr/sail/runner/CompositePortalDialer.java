/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.PortalPorts;
import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.time.Duration;
import java.util.Map;
import java.util.Objects;

/**
 * Runner-aware {@link PortalDialer} that tunnels HTTP portal TCP streams over {@link
 * RunnerStreamMux} when {@code containerName} lives on a remote runner, and falls back to the local
 * {@link PortalDialer} otherwise.
 */
public final class CompositePortalDialer implements PortalDialer {

  private static final Duration OPEN_TIMEOUT = Duration.ofSeconds(10);

  private final PortalDialer local;
  private final RunnerStore runners;
  private final RunnerRegistry registry;

  public CompositePortalDialer(PortalDialer local, RunnerStore runners, RunnerRegistry registry) {
    this.local = Objects.requireNonNull(local, "local");
    this.runners = Objects.requireNonNull(runners, "runners");
    this.registry = Objects.requireNonNull(registry, "registry");
  }

  @Override
  public void evict(String containerName) {
    local.evict(containerName);
  }

  @Override
  public Connection dial(String containerName, int port) throws IOException {
    PortalPorts.requireAllowed(port);
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.dial(containerName, port);
    }
    var target = assigned.get();
    if (target.revoked()) {
      throw new IOException("Assigned runner has been revoked.");
    }
    var stream =
        registry.openStream(
            target.runner().id(),
            Map.of(
                "kind",
                "portal",
                "project",
                target.project(),
                "workspace",
                target.workspace(),
                "port",
                port),
            OPEN_TIMEOUT);
    return new Connection() {
      @Override
      public InputStream input() {
        return stream.inputStream();
      }

      @Override
      public OutputStream output() {
        return stream.outputStream();
      }

      @Override
      public void close() {
        stream.close();
      }
    };
  }
}
