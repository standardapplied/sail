/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;

/**
 * Bounded UTF-8 byte line reader and socket permission helper for {@link RemoteCompanySocketProxy}.
 */
final class UnixSocketLines {

  private UnixSocketLines() {}

  static String readBoundedLine(InputStream in, int maxBytes) throws IOException {
    var out = new ByteArrayOutputStream(Math.min(maxBytes, 1024));
    int b;
    while ((b = in.read()) != -1) {
      if (b == '\n') {
        break;
      }
      if (b != '\r') {
        if (out.size() >= maxBytes) {
          throw new IOException("Company socket request exceeds " + maxBytes + " bytes.");
        }
        out.write(b);
      }
    }
    return out.size() == 0 && b == -1 ? null : out.toString(StandardCharsets.UTF_8);
  }

  static void setSocketPermissions(Path socketPath, boolean containerVisible) {
    try {
      Files.setPosixFilePermissions(
          socketPath,
          PosixFilePermissions.fromString(containerVisible ? "rw-rw-rw-" : "rw-------"));
    } catch (IOException | UnsupportedOperationException ignored) {
      var unused = ignored;
    }
  }
}
