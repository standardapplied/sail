/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.config.YamlUtil;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.ByteBuffer;
import java.nio.channels.SelectionKey;
import java.nio.channels.Selector;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.attribute.BasicFileAttributes;
import java.nio.file.attribute.PosixFilePermission;
import java.util.Map;
import java.util.Set;

/**
 * Shared bounded non-blocking {@code AF_UNIX} framing, stale-socket validation, and canonical
 * approval-key hashing for {@link SailCompanySocket} and {@link CompanySocketClient}.
 */
final class CompanyWire {

  private static final int READ_CHUNK_BYTES = 4096;
  private static final Set<PosixFilePermission> OWNER_DIR =
      Set.of(
          PosixFilePermission.OWNER_READ,
          PosixFilePermission.OWNER_WRITE,
          PosixFilePermission.OWNER_EXECUTE);

  record BoundedLine(String line, boolean oversized) {}

  private CompanyWire() {}

  /**
   * Prepares the parent directory (applying {@code 0700} to any newly created parent directory) and
   * safely removes a confirmed-stale Unix domain socket at {@code socketPath}. Refuses directories,
   * regular files, symlinks, and actively listening sockets.
   */
  static void prepareSocketPath(Path socketPath) throws IOException {
    var parent = socketPath.getParent();
    if (parent != null && !Files.exists(parent, LinkOption.NOFOLLOW_LINKS)) {
      Files.createDirectories(parent);
      Files.setPosixFilePermissions(parent, OWNER_DIR);
    }
    cleanStaleSocket(socketPath);
  }

  static void cleanStaleSocket(Path socketPath) throws IOException {
    BasicFileAttributes attrs;
    try {
      attrs =
          Files.readAttributes(socketPath, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
    } catch (NoSuchFileException absent) {
      return;
    }
    if (attrs.isDirectory()
        || attrs.isRegularFile()
        || attrs.isSymbolicLink()
        || !attrs.isOther()) {
      throw new IOException("Refusing to replace non-socket path: " + socketPath);
    }
    if (isListening(socketPath)) {
      throw new IOException("Company socket is already active: " + socketPath);
    }
    Files.deleteIfExists(socketPath);
  }

  private static boolean isListening(Path socketPath) {
    try (var probe = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      probe.configureBlocking(false);
      return probe.connect(UnixDomainSocketAddress.of(socketPath)) || probe.finishConnect();
    } catch (IOException stale) {
      return false;
    }
  }

  static BoundedLine readBoundedLine(
      SocketChannel channel,
      Selector selector,
      SelectionKey key,
      int maxBytes,
      long deadlineNanos,
      String timeoutMessage)
      throws IOException {
    var out = new ByteArrayOutputStream(Math.min(READ_CHUNK_BYTES, maxBytes));
    var chunk = ByteBuffer.allocate(READ_CHUNK_BYTES);
    var sawAny = false;
    key.interestOps(SelectionKey.OP_READ);
    while (true) {
      chunk.clear();
      var n = channel.read(chunk);
      if (n < 0) {
        return sawAny ? new BoundedLine(decodeLine(out), false) : null;
      }
      if (n == 0) {
        awaitReady(selector, deadlineNanos, timeoutMessage);
        continue;
      }
      sawAny = true;
      var arr = chunk.array();
      for (var i = 0; i < n; i++) {
        var b = arr[i];
        if (b == '\n') {
          return new BoundedLine(decodeLine(out), false);
        }
        if (out.size() >= maxBytes) {
          return new BoundedLine("", true);
        }
        out.write(b);
      }
    }
  }

  static void writeAll(
      SocketChannel channel,
      Selector selector,
      SelectionKey key,
      ByteBuffer buf,
      long deadlineNanos,
      String timeoutMessage)
      throws IOException {
    if (!buf.hasRemaining()) {
      return;
    }
    key.interestOps(SelectionKey.OP_WRITE);
    while (buf.hasRemaining()) {
      var written = channel.write(buf);
      if (written == 0 && buf.hasRemaining()) {
        awaitReady(selector, deadlineNanos, timeoutMessage);
      }
    }
  }

  static void awaitReady(Selector selector, long deadlineNanos, String timeoutMessage)
      throws IOException {
    var remainingNanos = deadlineNanos - System.nanoTime();
    if (remainingNanos <= 0L) {
      throw new IOException(timeoutMessage);
    }
    var waitMillis = Math.max(1L, (remainingNanos + 999_999L) / 1_000_000L);
    selector.selectedKeys().clear();
    var ready = selector.select(waitMillis);
    if (ready == 0 && deadlineNanos - System.nanoTime() <= 0L) {
      throw new IOException(timeoutMessage);
    }
  }

  @SuppressWarnings("unchecked")
  static Map<String, Object> dispatchLine(String line, int maxBytes, SailCompanyActions actions) {
    if (line.isBlank()) {
      return CompanyReadActions.error("Empty request");
    }
    Map<String, Object> req;
    try {
      req = YamlUtil.parseJsonLine(line, maxBytes);
    } catch (IllegalArgumentException malformed) {
      return CompanyReadActions.error(
          malformed.getMessage() == null ? "Malformed JSON request" : malformed.getMessage());
    }
    var action = req.get("action") == null ? "" : String.valueOf(req.get("action"));
    var argsObj = req.get("args");
    if (argsObj != null && !(argsObj instanceof Map<?, ?>)) {
      return CompanyReadActions.error("Field 'args' must be a JSON object");
    }
    var args =
        argsObj instanceof Map<?, ?> map ? (Map<String, Object>) map : Map.<String, Object>of();
    return actions.execute(action, args);
  }

  static String decodeLine(ByteArrayOutputStream out) {
    var bytes = out.toByteArray();
    var len = bytes.length;
    if (len > 0 && bytes[len - 1] == '\r') {
      len--;
    }
    return new String(bytes, 0, len, StandardCharsets.UTF_8);
  }
}
