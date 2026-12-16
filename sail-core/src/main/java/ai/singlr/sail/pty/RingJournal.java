/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.ArrayDeque;
import java.util.Optional;
import java.util.Set;

/**
 * A fixed-capacity ring of raw session bytes, journaled to one file that backs a live session's
 * replay — the whole history the host serves an attacher or a resync from. The layout is a small
 * header (magic, version, capacity, total bytes ever written, safe watermark) followed by the ring
 * region; the write position is always {@code totalWritten % capacity}.
 *
 * <p>The file is a session's working history and the one piece of it that outlives the host: a
 * successor reopens it and resumes at the same total, so a handoff loses no byte of replay. The
 * host deletes a session's ring when it removes the session and sweeps, at start, every ring of a
 * session it did not adopt. The file is created owner-only (0600) — session bytes are as private as
 * the socket that serves them.
 *
 * <p>The journal stores bytes and one number; it never inspects the stream. The session host owns
 * safety: it feeds the same bytes to a {@link TermBoundary} and calls {@link #markSafe()} at clean
 * points, and {@link #tail(int)} starts replay at the newest safe watermark still inside the window
 * — falling back to the raw window start, flagged unsafe, when history has overwritten it.
 */
public final class RingJournal implements Journal {

  private static final long MAGIC = 0x5341494C52494E47L;
  private static final int VERSION = 1;
  private static final int HEADER_BYTES = 40;
  private static final int HEADER_FIELDS = 36;

  private final FileChannel channel;
  private final long capacity;
  private long totalWritten;

  /**
   * The oldest safe replay start still inside the ring; the one checkpoint that survives a restart.
   */
  private long safeWatermark;

  /** Safe replay starts inside the ring, oldest first, at least a stride apart. */
  private final ArrayDeque<Long> checkpoints = new ArrayDeque<>();

  private RingJournal(FileChannel channel, long capacity, long totalWritten, long safeWatermark) {
    this.channel = channel;
    this.capacity = capacity;
    this.totalWritten = totalWritten;
    this.safeWatermark = safeWatermark;
    if (safeWatermark >= windowStart()) {
      checkpoints.add(safeWatermark);
    }
  }

  /** Checkpoints are spaced so the ring never holds more than a few dozen of them. */
  private long checkpointStride() {
    return Math.max(1, capacity / 64);
  }

  /** The oldest offset still in the ring. */
  private long windowStart() {
    return totalWritten - Math.min(totalWritten, capacity);
  }

  /** Opens or creates the journal at {@code path}; an existing file must match the capacity. */
  public static RingJournal open(Path path, long capacity) throws IOException {
    if (capacity <= 0) {
      throw new IllegalArgumentException("Ring capacity must be positive, got " + capacity + ".");
    }
    var channel = openOwnerOnly(path);
    if (channel.size() == 0) {
      var journal = new RingJournal(channel, capacity, 0, 0);
      journal.writeHeader();
      return journal;
    }
    var header = ByteBuffer.allocate(HEADER_BYTES);
    channel.read(header, 0);
    header.flip();
    if (header.remaining() < HEADER_FIELDS || header.getLong() != MAGIC) {
      var onDisk = channel.size();
      channel.close();
      throw new IOException(
          "Not a sail ring journal: "
              + path
              + " ("
              + onDisk
              + " bytes, header "
              + java.util.HexFormat.of().formatHex(header.array(), 0, Math.min(8, header.limit()))
              + "). Remove the file to start a fresh history.");
    }
    var version = header.getInt();
    if (version != VERSION) {
      channel.close();
      throw new IOException(
          "Ring journal "
              + path
              + " is version "
              + version
              + "; this build reads "
              + VERSION
              + ".");
    }
    var storedCapacity = header.getLong();
    if (storedCapacity != capacity) {
      channel.close();
      throw new IOException(
          "Ring journal "
              + path
              + " has capacity "
              + storedCapacity
              + ", not "
              + capacity
              + ". Remove the file to resize.");
    }
    var totalWritten = header.getLong();
    var safeWatermark = header.getLong();
    var held = HEADER_BYTES + Math.min(totalWritten, capacity);
    var onDisk = channel.size();
    if (onDisk < held) {
      channel.close();
      throw new IOException(
          "Ring journal "
              + path
              + " is truncated: "
              + onDisk
              + " bytes on disk, "
              + held
              + " expected. Remove the file to start a fresh history.");
    }
    return new RingJournal(channel, capacity, totalWritten, safeWatermark);
  }

  private static FileChannel openOwnerOnly(Path path) throws IOException {
    var options =
        Set.of(StandardOpenOption.CREATE, StandardOpenOption.READ, StandardOpenOption.WRITE);
    try {
      return FileChannel.open(
          path,
          options,
          PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")));
    } catch (UnsupportedOperationException notPosix) {
      return FileChannel.open(
          path, StandardOpenOption.CREATE, StandardOpenOption.READ, StandardOpenOption.WRITE);
    }
  }

  /** Appends {@code buf[0..len)} to the ring and persists the header. */
  @Override
  public void append(byte[] buf, int len) throws IOException {
    var offset = 0;
    while (offset < len) {
      var position = totalWritten % capacity;
      var chunk = (int) Math.min(len - offset, capacity - position);
      channel.write(ByteBuffer.wrap(buf, offset, chunk), HEADER_BYTES + position);
      totalWritten += chunk;
      offset += chunk;
    }
    writeHeader();
  }

  /**
   * Records that the stream is at a safe replay boundary right now. The journal keeps every such
   * boundary still inside the ring (a stride apart, so the set stays small); a replay of any width
   * then starts at the oldest boundary inside its window, so a late attacher gets the most history
   * the ring can offer, and never a screen that begins mid-sequence.
   */
  @Override
  public void markSafe() throws IOException {
    var boundary = totalWritten;
    var start = windowStart();
    while (!checkpoints.isEmpty() && checkpoints.peekFirst() < start) {
      checkpoints.pollFirst();
    }
    if (checkpoints.isEmpty() || boundary - checkpoints.peekLast() >= checkpointStride()) {
      checkpoints.addLast(boundary);
    }
    var oldest = checkpoints.peekFirst();
    if (oldest != safeWatermark) {
      safeWatermark = oldest;
      writeHeader();
    }
  }

  /**
   * The newest at-most-{@code maxBytes} of history, starting at the oldest safe boundary inside
   * that window when there is one that keeps at least half of it; otherwise from the window start,
   * flagged unsafe so the client clears its screen before applying. The half rule is what keeps a
   * long line from replaying as nothing: a stream whose only boundary inside the window is its very
   * end would otherwise hand a resynced subscriber an empty, "safe" screen, the bytes it missed
   * never shown.
   */
  @Override
  public Journal.Tail tail(int maxBytes) throws IOException {
    var from = Math.max(windowStart(), totalWritten - maxBytes);
    var available = totalWritten - from;
    var safe = false;
    for (var checkpoint : checkpoints) {
      if (checkpoint >= from) {
        if (checkpoint - from <= available / 2) {
          from = checkpoint;
          safe = true;
        }
        break;
      }
    }
    return new Journal.Tail(from, safe, read(from));
  }

  @Override
  public Journal.Tail window() throws IOException {
    var from = windowStart();
    return new Journal.Tail(from, false, read(from));
  }

  @Override
  public Optional<byte[]> since(long fromOffset) throws IOException {
    if (fromOffset < windowStart() || fromOffset > totalWritten) {
      return Optional.empty();
    }
    return Optional.of(read(fromOffset));
  }

  private byte[] read(long from) throws IOException {
    var length = (int) (totalWritten - from);
    var bytes = new byte[length];
    var read = 0;
    while (read < length) {
      var position = (from + read) % capacity;
      var chunk = (int) Math.min(length - read, capacity - position);
      var slice = ByteBuffer.wrap(bytes, read, chunk);
      channel.read(slice, HEADER_BYTES + position);
      read += chunk;
    }
    return bytes;
  }

  @Override
  public long capacity() {
    return capacity;
  }

  @Override
  public long totalWritten() {
    return totalWritten;
  }

  private void writeHeader() throws IOException {
    var header = ByteBuffer.allocate(HEADER_BYTES);
    header
        .putLong(MAGIC)
        .putInt(VERSION)
        .putLong(capacity)
        .putLong(totalWritten)
        .putLong(safeWatermark);
    header.limit(HEADER_BYTES).position(0);
    channel.write(header, 0);
  }

  @Override
  public void close() throws IOException {
    channel.close();
  }
}
