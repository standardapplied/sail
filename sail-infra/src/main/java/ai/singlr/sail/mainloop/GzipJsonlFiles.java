/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import com.standardapplied.helios.session.store.SessionEntry;
import com.standardapplied.helios.session.store.SessionEntryJson;
import com.standardapplied.helios.session.store.SessionStoreException;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.List;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;

/** Append-only GZIP-compressed JSONL file I/O for {@link ColdTraceSessionStore}. */
final class GzipJsonlFiles {

  private GzipJsonlFiles() {}

  static void appendCompressed(Path target, byte[] rawBytes) {
    try (var out =
            Files.newOutputStream(target, StandardOpenOption.CREATE, StandardOpenOption.APPEND);
        var gzip = new GZIPOutputStream(out)) {
      gzip.write(rawBytes);
      gzip.finish();
    } catch (IOException e) {
      throw new SessionStoreException("Failed to append compressed trace " + target, e);
    }
  }

  static List<SessionEntry> readEntries(Path path) {
    var result = new ArrayList<SessionEntry>();
    for (var line : readLines(path)) {
      if (!line.isBlank()) {
        result.add(SessionEntryJson.read(line));
      }
    }
    return result;
  }

  static List<String> readLines(Path path) {
    if (!Files.exists(path)) {
      return List.of();
    }
    var lines = new ArrayList<String>();
    try (var in = Files.newInputStream(path);
        var gzip = new GZIPInputStream(in);
        var reader = new BufferedReader(new InputStreamReader(gzip, StandardCharsets.UTF_8))) {
      String line;
      while ((line = reader.readLine()) != null) {
        lines.add(line);
      }
      return lines;
    } catch (IOException e) {
      throw new SessionStoreException("Failed to read compressed trace " + path, e);
    }
  }

  static long sizeOf(Path path) {
    try {
      return Files.exists(path) ? Files.size(path) : 0L;
    } catch (IOException e) {
      return 0L;
    }
  }
}
