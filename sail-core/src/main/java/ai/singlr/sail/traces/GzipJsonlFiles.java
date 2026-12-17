/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.traces;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;

/**
 * Append-only concatenated GZIP JSONL I/O using Java stdlib streams. Each append compresses a
 * complete GZIP member in memory before writing it under an exclusive file lock in append mode, so
 * partial or interleaved GZIP members cannot occur and subsequent appends remain readable through
 * {@link GZIPInputStream}.
 */
public final class GzipJsonlFiles {

  private GzipJsonlFiles() {}

  /**
   * Appends one JSONL line as a finished GZIP member to {@code target}, creating parent directories
   * and the file if absent.
   *
   * @throws IllegalArgumentException if {@code jsonLine} is null, contains a line break, or {@code
   *     target} is a symbolic link
   */
  public static void appendLine(Path target, String jsonLine) {
    Objects.requireNonNull(target, "target");
    requireSingleLine(jsonLine);
    appendCompressedMember(target, (jsonLine + "\n").getBytes(StandardCharsets.UTF_8));
  }

  /**
   * Appends {@code jsonLines} as one finished GZIP member to {@code target}. No-op when empty.
   *
   * @throws IllegalArgumentException if any line is null, contains a line break, or {@code target}
   *     is a symbolic link
   */
  public static void appendLines(Path target, List<String> jsonLines) {
    Objects.requireNonNull(target, "target");
    Objects.requireNonNull(jsonLines, "jsonLines");
    if (jsonLines.isEmpty()) {
      return;
    }
    var payload = new StringBuilder();
    for (var line : jsonLines) {
      requireSingleLine(line);
      payload.append(line).append('\n');
    }
    appendCompressedMember(target, payload.toString().getBytes(StandardCharsets.UTF_8));
  }

  /** Reads all lines across every concatenated GZIP member in {@code path}, or empty if absent. */
  public static List<String> readLines(Path path) {
    Objects.requireNonNull(path, "path");
    if (Files.isSymbolicLink(path)) {
      throw new IllegalArgumentException("Refusing to read symbolic link: " + path);
    }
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
      return List.copyOf(lines);
    } catch (IOException e) {
      throw new UncheckedIOException("Failed to read compressed trace " + path, e);
    }
  }

  private static void appendCompressedMember(Path target, byte[] rawBytes) {
    if (Files.isSymbolicLink(target)) {
      throw new IllegalArgumentException("Refusing to append to symbolic link: " + target);
    }
    try {
      var parent = target.getParent();
      if (parent != null) {
        Files.createDirectories(parent);
      }
      var member = compressMember(rawBytes);
      try (var channel =
              FileChannel.open(
                  target,
                  StandardOpenOption.CREATE,
                  StandardOpenOption.WRITE,
                  StandardOpenOption.APPEND);
          var ignored = channel.lock()) {
        var buffer = ByteBuffer.wrap(member);
        while (buffer.hasRemaining()) {
          channel.write(buffer);
        }
      }
    } catch (IOException e) {
      throw new UncheckedIOException("Failed to append compressed trace " + target, e);
    }
  }

  private static byte[] compressMember(byte[] rawBytes) throws IOException {
    var out = new ByteArrayOutputStream(Math.max(64, rawBytes.length / 2));
    try (var gzip = new GZIPOutputStream(out)) {
      gzip.write(rawBytes);
      gzip.finish();
    }
    return out.toByteArray();
  }

  private static void requireSingleLine(String jsonLine) {
    if (jsonLine == null || jsonLine.indexOf('\n') >= 0 || jsonLine.indexOf('\r') >= 0) {
      throw new IllegalArgumentException("Trace event must be a single JSONL line");
    }
  }
}
