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

    @Override
    void close() throws IOException;
  }

  Connection dial(String containerName, int port) throws IOException;
}
