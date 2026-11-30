/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.nio.channels.ReadableByteChannel;
import java.time.Duration;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;
import java.util.function.LongSupplier;
import java.util.function.Predicate;

/**
 * The host's drops: each one a files connection gives itself to from its first frame, its frames
 * read and its bytes hashed on a platform thread of its own ({@link #reader}), which the system
 * time-slices, so drops hashing flat out never hold the carriers every terminal's virtual threads
 * run on; the host cap bounds how many such threads there are.
 *
 * <p>The bounds, every one said in ARCHITECTURE.md's drop door: at most {@link #UNDER_WAY} drops
 * under way on the host and {@link #PER_PERSON} for one person, the ones waiting to be resumed
 * among them; a drop whose connection is lost waits {@link #RESUMABLE} for the same person to
 * resume it in the same workspace by its transfer, then is cut; a drop that moves no bytes, from
 * its client or into its workspace, for {@link #IDLE} is cut and refused in words saying so.
 *
 * <p>A resume for a drop still served on another connection (a roam, a sleep, a path that died
 * without a word) takes it over: that connection is closed, and the drop goes on here once it let
 * go. A drop's last answer, landed or refused, is kept for {@link #RESUMABLE} (a person's last
 * {@link #PER_PERSON}), so a client that lost its connection before the answer came is told it on
 * resuming, never "nothing was added" for a drop that landed. A drop's answer is sent once it holds
 * no slot and, when refused, nothing of it is left; whatever ends its reading, it is cut unless it
 * landed or was parked. Progress is said every {@link #PROGRESS_BYTES} or {@link #PROGRESS_EVERY},
 * for the client's bar alone: nothing waits for it. Its log lines carry counts, sizes and times,
 * never a name; its times are read from {@code clock}, in nanoseconds.
 */
final class Drops {

  static final int UNDER_WAY = 8;
  static final int PER_PERSON = 2;
  static final Duration RESUMABLE = Duration.ofMinutes(2);
  static final Duration IDLE = Duration.ofMinutes(2);
  static final long PROGRESS_BYTES = 4L << 20;
  static final Duration PROGRESS_EVERY = Duration.ofMillis(250);

  static final String UNRESUMABLE =
      "That drop cannot be resumed: it ended, or waited more than 2 minutes; drop again whatever"
          + " is not in the workspace.";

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

  /** Writes one log line: its event, the person, the workspace, and its counts. */
  @FunctionalInterface
  interface Log {
    void line(String event, String person, String container, String counts);
  }

  private final DropSlots slots;
  private final Duration idle;
  private final LongSupplier clock;
  private final Log log;

  Drops(Duration resumable, Duration idle, LongSupplier clock, Log log) {
    this.slots = new DropSlots(resumable);
    this.idle = idle;
    this.clock = clock;
    this.log = log;
  }

  /** Starts {@code reading}, a drop's, on a platform thread of its own. */
  static Thread reader(Runnable reading) {
    return Thread.ofPlatform().name("pty-drop-reader").start(reading);
  }

  /** Serves the drop {@code begin} opens on {@code in}, until it lands, is cut or is lost. */
  void begin(ReadableByteChannel in, PtyMessage.DropBegin begin, Place place)
      throws InterruptedException {
    DropTransfer transfer = null;
    try {
      transfer = slots.admit(place.person(), place.container(), in);
      transfer.staged(Drop.begin(begin, place.connection(), place.session()));
    } catch (Drop.Refused refused) {
      if (transfer != null) {
        slots.forget(transfer);
      }
      log.line(
          "drop-refused " + refused.kind().wire(), place.person(), place.container(), "bytes=0");
      refuse(place, refused);
      return;
    } catch (RuntimeException crashed) {
      if (transfer != null) {
        slots.forget(transfer);
      }
      throw crashed;
    }
    place.reply().accept(new PtyMessage.DropReady(transfer.id(), transfer.drop().free()));
    serve(transfer, in, place, clock.getAsLong());
  }

  /**
   * Serves drop {@code m.transfer()} again on {@code in}, when {@code place}'s person may still
   * change the workspace and the drop is theirs, in this workspace: taken over from a connection
   * that still serves it, or answered as it ended.
   */
  void resume(ReadableByteChannel in, PtyMessage.DropResume m, Place place)
      throws InterruptedException {
    try {
      Drop.permitted(place.connection());
    } catch (Drop.Refused refused) {
      refuse(place, refused);
      return;
    }
    while (true) {
      switch (slots.claim(m.transfer(), place.person(), place.container(), in)) {
        case DropTransfer.Claim.Ended ended -> {
          place.reply().accept(ended.answer());
          return;
        }
        case DropTransfer.Claim.Served served -> served.takeOver();
        case DropTransfer.Claim.Resumed resumed -> {
          var drop = resumed.transfer().drop();
          drop.resumed();
          place.reply().accept(drop.position());
          serve(resumed.transfer(), in, place, clock.getAsLong());
          return;
        }
      }
    }
  }

  /** How many drops the host has under way, waiting ones among them. */
  int underWay() {
    return slots.underWay();
  }

  private void serve(DropTransfer transfer, ReadableByteChannel in, Place place, long started)
      throws InterruptedException {
    var reading = reader(() -> served(transfer, in, place, started));
    try {
      reading.join();
    } catch (InterruptedException stopped) {
      reading.interrupt();
      reading.join();
      throw stopped;
    }
  }

  /** Reads the drop's frames until it settles: landed, cut, refused or parked, never none. */
  private void served(DropTransfer transfer, ReadableByteChannel in, Place place, long started) {
    var settled = false;
    var drop = transfer.drop();
    transfer.watch(in, started, clock, idle);
    try {
      settled = stream(transfer, in, place, started);
    } catch (Drop.Refused refused) {
      settled = ended(transfer, place, transfer.idle() ? idled() : refused);
    } catch (PtyWire.Corrupt corrupt) {
      settled = ended(transfer, place, transfer.idle() ? idled() : unreadable());
    } catch (IOException lost) {
      if (transfer.idle()) {
        settled = ended(transfer, place, idled());
      } else if (transfer.unstaged()) {
        settled = ended(transfer, place, drop.stopped());
      } else {
        settled = park(transfer, place);
      }
    } catch (InterruptedException stopped) {
      settled = ended(transfer, place, stoppedTaking());
    } finally {
      if (!settled) {
        ended(transfer, place, stoppedTaking());
      }
    }
  }

  /** Takes the drop's frames: true once it landed or was cancelled. */
  private boolean stream(DropTransfer transfer, ReadableByteChannel in, Place place, long started)
      throws Drop.Refused, IOException, InterruptedException {
    var drop = transfer.drop();
    var said = drop.bytes();
    var at = clock.getAsLong();
    while (true) {
      switch (PtyWire.read(in)) {
        case PtyMessage.DropEntry entry -> drop.entry(entry);
        case PtyMessage.DropBytes chunk -> drop.bytes(chunk);
        case PtyMessage.DropFileEnd end -> drop.fileEnd(end);
        case PtyMessage.DropEnd end -> {
          if (!transfer.landing()) {
            throw idled();
          }
          landed(transfer, place, started);
          return true;
        }
        case PtyMessage.DropCancel cancel -> {
          drop.cut();
          slots.forget(transfer);
          log.line("drop-cancelled", place.person(), place.container(), "bytes=" + drop.bytes());
          return true;
        }
        default ->
            throw new Drop.Refused(
                FilesRefusal.FAILED, "A drop's connection carries drop frames alone.");
      }
      var now = clock.getAsLong();
      transfer.moved(now);
      if (drop.bytes() - said >= PROGRESS_BYTES || now - at >= PROGRESS_EVERY.toNanos()) {
        place.reply().accept(drop.position());
        said = drop.bytes();
        at = now;
      }
    }
  }

  private void landed(DropTransfer transfer, Place place, long started)
      throws InterruptedException {
    var drop = transfer.drop();
    try {
      var landed = new PtyMessage.DropLanded(drop.land(place.connection()));
      slots.settle(transfer, landed);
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
      place.reply().accept(landed);
    } catch (Drop.Refused refused) {
      ended(transfer, place, refused);
    }
  }

  /** Cuts the drop and answers {@code refused}, kept for a resume: true, as it settled it. */
  private boolean ended(DropTransfer transfer, Place place, Drop.Refused refused) {
    var drop = transfer.drop();
    drop.cut();
    slots.settle(transfer, refused.frame());
    log.line(
        "drop-refused " + refused.kind().wire(),
        place.person(),
        place.container(),
        "bytes=" + drop.bytes());
    refuse(place, refused);
    return true;
  }

  /**
   * Parks the drop for its person to resume, logged before a resume waiting for it is let in: true,
   * as it settled it.
   */
  private boolean park(DropTransfer transfer, Place place) {
    log.line("drop-lost", place.person(), place.container(), "bytes=" + transfer.drop().bytes());
    slots.park(transfer, () -> expire(transfer));
    return true;
  }

  private void expire(DropTransfer transfer) {
    if (!slots.expire(transfer)) {
      return;
    }
    var drop = transfer.drop();
    drop.cut();
    log.line("drop-expired", transfer.person(), transfer.container(), "bytes=" + drop.bytes());
  }

  private void refuse(Place place, Drop.Refused refused) {
    place.reply().accept(refused.frame());
  }

  private static Drop.Refused idled() {
    return new Drop.Refused(
        FilesRefusal.FAILED,
        "The drop moved no bytes for "
            + IDLE.toMinutes()
            + " minutes, so Sail ended it and nothing was added; drop again.");
  }

  private static Drop.Refused unreadable() {
    return new Drop.Refused(
        FilesRefusal.FAILED, "The drop sent a frame Sail cannot read, so nothing was added.");
  }

  private static Drop.Refused stoppedTaking() {
    return new Drop.Refused(
        FilesRefusal.FAILED, "Sail stopped taking the drop; nothing was added.");
  }
}
