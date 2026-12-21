/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

/**
 * Seam for opening a raw TCP byte stream to {@code 127.0.0.1:<port>} inside a thread's container.
 * Production dials through {@link IncusPortalDialer}; unit tests inject a loopback socket dialer.
 */
@FunctionalInterface
public interface PortalDialer {

  interface Connection extends AutoCloseable {

    InputStream input();

    OutputStream output();

    /**
     * Returns {@code true} when this connection is a clean raw TCP socket eligible for HTTP/1.1
     * keep-alive reuse by {@code PortalConnectionPool}. Process-bridged and multiplexed streams
     * default to {@code false}.
     */
    default boolean isPoolable() {
      return false;
    }

    @Override
    void close() throws IOException;
  }

  Connection dial(String containerName, int port) throws IOException;

  /** Evicts any cached network state for {@code containerName} on stop/delete/recreate. */
  default void evict(String containerName) {}
}
