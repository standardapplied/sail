/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.nio.channels.ReadableByteChannel;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;
import java.util.function.LongSupplier;
import java.util.function.Predicate;

/**
 * The host's drops: each one a files connection gives itself to from its first frame, served frame
 * by frame on that connection's own thread ({@link Drop}). At most {@link #UNDER_WAY} are under way
 * on the host, the ones waiting to be resumed among them. A drop whose connection is lost waits
 * {@link #RESUMABLE} for the same person to resume it in the same workspace by its transfer, then
 * is cut. Progress is said every {@link #PROGRESS_BYTES} or {@link #PROGRESS_EVERY}, for the
 * client's bar alone: nothing waits for it. A drop's last answer is sent once it holds no slot and,
 * when refused, nothing of it is left. Its log lines carry counts, sizes and times, never a name;
 * its times are read from {@code clock}, in nanoseconds.
 */
final class Drops {

  static final int UNDER_WAY = 8;
  static final Duration RESUMABLE = Duration.ofMinutes(2);
  static final long PROGRESS_BYTES = 4L << 20;
  static final Duration PROGRESS_EVERY = Duration.ofMillis(250);

  /**
   * Where a drop is served: the person's handle, the files connection it lands as a write of,
   * whether a session is the person's own to drop into, and how to answer.
   */
  record Place(
      String person,
      FilesConnection connection,
      Predicate<String> session,
      Consumer<PtyMessage> reply) {

    String container() {
      return connection.container();
    }
  }

  /** A drop and who may resume it, with the cut that waits while no connection serves it. */
  private record Held(Drop drop, String container, String person, CompletableFuture<Void> cut) {}

  /** Writes one log line: its event, the person, the workspace, and its counts. */
  @FunctionalInterface
  interface Log {
    void line(String event, String person, String container, String counts);
  }

  private final Duration resumable;
  private final LongSupplier clock;
  private final Log log;
  private final Map<String, Held> held = new HashMap<>();
  private final SecureRandom random = new SecureRandom();
  private int serving;

  Drops(Duration resumable, LongSupplier clock, Log log) {
    this.resumable = resumable;
    this.clock = clock;
    this.log = log;
  }

  /** Serves the drop {@code begin} opens on {@code in}, until it lands, is cut or is lost. */
  void begin(ReadableByteChannel in, PtyMessage.DropBegin begin, Place place)
      throws InterruptedException {
    if (!admit()) {
      refuse(place, new Drop.Refused(FilesRefusal.BUSY, busy()));
      return;
    }
    Drop drop;
    try {
      drop = Drop.begin(begin, place.connection(), place.session());
    } catch (Drop.Refused refused) {
      release();
      log.line(
          "drop-refused " + refused.kind().wire(), place.person(), place.container(), "bytes=0");
      refuse(place, refused);
      return;
    }
    var transfer = HexFormat.of().formatHex(token());
    place.reply().accept(new PtyMessage.DropReady(transfer, drop.free()));
    serve(in, transfer, drop, place, clock.getAsLong());
  }

  /** Serves drop {@code m.transfer()} again on {@code in}, when {@code place}'s person may. */
  void resume(ReadableByteChannel in, PtyMessage.DropResume m, Place place)
      throws InterruptedException {
    Held resumed;
    synchronized (held) {
      resumed = held.get(m.transfer());
      if (resumed == null
          || !resumed.container().equals(place.container())
          || !resumed.person().equals(place.person())) {
        resumed = null;
      } else {
        resumed.cut().cancel(false);
        held.remove(m.transfer());
        serving++;
      }
    }
    if (resumed == null) {
      refuse(
          place,
          new Drop.Refused(
              FilesRefusal.NOT_RESUMABLE,
              "That drop cannot be resumed: it ended, or waited more than 2 minutes. Nothing was added; drop again."));
      return;
    }
    resumed.drop().resumed();
    place.reply().accept(resumed.drop().position());
    serve(in, m.transfer(), resumed.drop(), place, clock.getAsLong());
  }

  /** How many drops the host has under way, waiting ones among them. */
  int underWay() {
    synchronized (held) {
      return serving + held.size();
    }
  }

  private void serve(ReadableByteChannel in, String transfer, Drop drop, Place place, long started)
      throws InterruptedException {
    var said = drop.bytes();
    var at = clock.getAsLong();
    try {
      while (true) {
        switch (PtyWire.read(in)) {
          case PtyMessage.DropEntry entry -> drop.entry(entry);
          case PtyMessage.DropBytes chunk -> drop.bytes(chunk);
          case PtyMessage.DropFileEnd end -> drop.fileEnd(end);
          case PtyMessage.DropEnd end -> {
            landed(drop, place, started);
            return;
          }
          case PtyMessage.DropCancel cancel -> {
            end(drop, "drop-cancelled", place);
            return;
          }
          default ->
              throw new Drop.Refused(
                  FilesRefusal.FAILED, "A drop's connection carries drop frames alone.");
        }
        var now = clock.getAsLong();
        if (drop.bytes() - said >= PROGRESS_BYTES || now - at >= PROGRESS_EVERY.toNanos()) {
          place.reply().accept(drop.position());
          said = drop.bytes();
          at = now;
        }
      }
    } catch (Drop.Refused refused) {
      end(drop, "drop-refused " + refused.kind().wire(), place);
      refuse(place, refused);
    } catch (IOException lost) {
      park(transfer, drop, place);
    }
  }

  private void landed(Drop drop, Place place, long started) throws InterruptedException {
    try {
      var names = drop.land(place.connection());
      release();
      log.line(
          "drop-landed",
          place.person(),
          place.container(),
          "items=%d bytes=%d ms=%d hash_ms=%d wait_ms=%d"
              .formatted(
                  drop.declared().items(),
                  drop.bytes(),
                  TimeUnit.NANOSECONDS.toMillis(clock.getAsLong() - started),
                  TimeUnit.NANOSECONDS.toMillis(drop.hashing()),
                  TimeUnit.NANOSECONDS.toMillis(drop.waiting())));
      place.reply().accept(new PtyMessage.DropLanded(names));
    } catch (Drop.Refused refused) {
      end(drop, "drop-refused " + refused.kind().wire(), place);
      refuse(place, refused);
    }
  }

  private void park(String transfer, Drop drop, Place place) {
    var cut =
        CompletableFuture.runAsync(
            () -> expire(transfer),
            CompletableFuture.delayedExecutor(resumable.toMillis(), TimeUnit.MILLISECONDS));
    synchronized (held) {
      serving--;
      held.put(transfer, new Held(drop, place.container(), place.person(), cut));
    }
    log.line("drop-lost", place.person(), place.container(), "bytes=" + drop.bytes());
  }

  private void expire(String transfer) {
    Held expired;
    synchronized (held) {
      expired = held.remove(transfer);
    }
    if (expired != null) {
      expired.drop().cut();
      log.line(
          "drop-expired", expired.person(), expired.container(), "bytes=" + expired.drop().bytes());
    }
  }

  private void end(Drop drop, String event, Place place) {
    drop.cut();
    release();
    log.line(event, place.person(), place.container(), "bytes=" + drop.bytes());
  }

  private boolean admit() {
    synchronized (held) {
      if (serving + held.size() >= UNDER_WAY) {
        return false;
      }
      serving++;
      return true;
    }
  }

  private void release() {
    synchronized (held) {
      serving--;
    }
  }

  private void refuse(Place place, Drop.Refused refused) {
    place.reply().accept(refused.frame());
  }

  private static String busy() {
    return "The runner has "
        + UNDER_WAY
        + " drops under way, the most it takes; try again in a moment.";
  }

  private byte[] token() {
    var bytes = new byte[16];
    random.nextBytes(bytes);
    return bytes;
  }
}
