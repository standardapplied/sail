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
 * <p>The bounds, every one said in ARCHITECTURE.md's drop door: how many drops may be under way, on
 * the host and for one person, are {@link DropSlots}'; a drop whose connection is lost waits {@link
 * #RESUMABLE} for the same person to resume it in the same workspace by its transfer, then is cut;
 * a drop that moves no bytes, from its client or into its workspace, for {@link #IDLE} is cut and
 * refused in words saying so, its stream's end and the workspace's unpacking of it among them; a
 * landing's run that says nothing for {@link #LANDING} while it says its names, as a save's after
 * its go, is ended, so the workspace's write lock it holds is always let go; its flush, under no
 * lock, is ended once {@link #flush} of its bytes passed.
 *
 * <p>A resume for a drop still served on another connection (a roam, a sleep, a path that died
 * without a word) takes it over: that connection is closed, and the drop goes on here once it let
 * go. A drop's last answer, landed or refused, is kept for {@link #RESUMABLE} (a person's last
 * {@link DropSlots#PER_PERSON}), so a client that lost its connection before the answer came is
 * told it on resuming, never "nothing was added" for a drop that landed. A drop's answer is sent
 * once it holds no slot and, when refused, nothing of it is left; whatever ends its reading, it is
 * cut unless it landed or was parked. Progress is said every {@link #PROGRESS_BYTES} or {@link
 * #PROGRESS_EVERY}, for the client's bar alone: nothing waits for it. Its log lines carry counts,
 * sizes and times, never a name; its times are read from {@code clock}, in nanoseconds.
 */
final class Drops {

  static final Duration RESUMABLE = Duration.ofMinutes(2);
  static final Duration IDLE = Duration.ofMinutes(2);
  static final Duration LANDING = FilesConnection.AFTER_GO;

  /**
   * A landing's flush bound, {@link #flush}: this, then {@link #FLUSH_PER_GIB} for each GiB it
   * landed, at most {@link #FLUSH_MOST}. The fleet measured 6.1 s for {@code sync -f} after a 1 GiB
   * {@code tar -x}, so a healthy flush is never cut and only a frozen disk meets it.
   */
  static final Duration FLUSH_BASE = Duration.ofSeconds(10);

  static final Duration FLUSH_PER_GIB = Duration.ofSeconds(10);
  static final Duration FLUSH_MOST = Duration.ofMinutes(5);
  static final long PROGRESS_BYTES = 4L << 20;
  static final Duration PROGRESS_EVERY = Duration.ofMillis(250);

  /** Why a second begin or a resume on a drop's own connection is refused. */
  static final String ONE_AT_A_TIME = "A drop's connection carries one drop at a time.";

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
  private final DropLanding.Bound landing;
  private final Duration idle;
  private final LongSupplier clock;
  private final Log log;

  Drops(Duration resumable, Duration idle, LongSupplier clock, Log log) {
    this(resumable, idle, clock, log, DropSlots.Later.REAL);
  }

  Drops(Duration resumable, Duration idle, LongSupplier clock, Log log, DropSlots.Later later) {
    this.slots = new DropSlots(resumable, later);
    this.landing = new DropLanding.Bound(later, clock, LANDING);
    this.idle = idle;
    this.clock = clock;
    this.log = log;
  }

  /**
   * How long a landing of {@code bytes} may take to flush: {@link #FLUSH_BASE} plus {@link
   * #FLUSH_PER_GIB} per GiB, at most {@link #FLUSH_MOST}.
   */
  static Duration flush(long bytes) {
    var bound = FLUSH_BASE.plus(FLUSH_PER_GIB.multipliedBy(bytes >> 20).dividedBy(1024));
    return bound.compareTo(FLUSH_MOST) > 0 ? FLUSH_MOST : bound;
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
      transfer.staged(DropStart.begin(begin, place.connection(), place.session(), clock));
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
    var drop = transfer.drop();
    place.reply().accept(new PtyMessage.DropReady(transfer.id(), drop.free()));
    log.line(
        "drop-ready",
        place.person(),
        place.container(),
        "stage_ms=%d ask_ms=%d"
            .formatted(
                TimeUnit.NANOSECONDS.toMillis(drop.split().staging()),
                TimeUnit.NANOSECONDS.toMillis(drop.split().asking())));
    serve(transfer, in, place, clock.getAsLong());
  }

  /**
   * Serves drop {@code m.transfer()} again on {@code in}, when {@code place}'s person may still
   * change the workspace and the drop is theirs, in this workspace: taken over from a connection
   * that still serves it, or answered as it ended.
   */
  void resume(ReadableByteChannel in, PtyMessage.DropResume m, Place place)
      throws InterruptedException {
    var started = clock.getAsLong();
    try {
      DropStart.permitted(place.connection());
    } catch (Drop.Refused refused) {
      refuse(place, refused);
      return;
    }
    var permitted = clock.getAsLong();
    var takingOver = 0L;
    while (true) {
      switch (slots.claim(m.transfer(), place.person(), place.container(), in)) {
        case DropTransfer.Claim.Ended ended -> {
          place.reply().accept(ended.answer());
          return;
        }
        case DropTransfer.Claim.Served served -> {
          var at = clock.getAsLong();
          served.takeOver();
          takingOver += clock.getAsLong() - at;
        }
        case DropTransfer.Claim.Resumed resumed -> {
          var drop = resumed.transfer().drop();
          drop.resumed();
          place.reply().accept(drop.position());
          var ready = clock.getAsLong();
          log.line(
              "drop-resumed",
              place.person(),
              place.container(),
              "ask_ms=%d claim_ms=%d park_wait_ms=%d ready_ms=%d"
                  .formatted(
                      TimeUnit.NANOSECONDS.toMillis(permitted - started),
                      TimeUnit.NANOSECONDS.toMillis(ready - permitted - takingOver),
                      TimeUnit.NANOSECONDS.toMillis(takingOver),
                      TimeUnit.NANOSECONDS.toMillis(ready - started)));
          serve(resumed.transfer(), in, place, ready);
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
    var drop = transfer.drop();
    var settled = false;
    transfer.watch(in, started, clock, idle);
    try {
      stream(transfer, drop, in, place, started);
      settled = true;
    } catch (Drop.Refused refused) {
      settled = ended(transfer, drop, place, refused);
    } catch (PtyWire.Corrupt corrupt) {
      settled = ended(transfer, drop, place, unreadable());
    } catch (IOException lost) {
      settled =
          transfer.parking() ? park(transfer, drop, place) : ended(transfer, drop, place, null);
    } catch (InterruptedException stopped) {
      settled = ended(transfer, drop, place, stoppedTaking());
    } finally {
      if (!settled) {
        ended(transfer, drop, place, stoppedTaking());
      }
    }
  }

  /**
   * Takes the drop's frames, once no save is found stuck in the workspace, until it landed or was
   * cancelled; its stream's end and the workspace's unpacking of it are taken while its idle watch
   * still bounds them, then it lands.
   */
  private void stream(
      DropTransfer transfer, Drop drop, ReadableByteChannel in, Place place, long started)
      throws Drop.Refused, IOException, InterruptedException {
    drop.checked(place.connection());
    var said = drop.bytes();
    var at = clock.getAsLong();
    while (true) {
      switch (PtyWire.read(in)) {
        case PtyMessage.DropEntry entry -> drop.entry(entry);
        case PtyMessage.DropBytes chunk -> drop.bytes(chunk);
        case PtyMessage.DropFileEnd end -> drop.fileEnd(end);
        case PtyMessage.DropEnd end -> {
          drop.finish();
          if (!transfer.landing()) {
            throw cut(transfer, drop);
          }
          landed(transfer, drop, place, started);
          return;
        }
        case PtyMessage.DropCancel cancel -> {
          var bytes = drop.bytes();
          drop.cut();
          slots.forget(transfer);
          log.line("drop-cancelled", place.person(), place.container(), "bytes=" + bytes);
          return;
        }
        case PtyMessage.DropBegin again ->
            throw new Drop.Refused(FilesRefusal.FAILED, ONE_AT_A_TIME);
        case PtyMessage.DropResume again ->
            throw new Drop.Refused(FilesRefusal.FAILED, ONE_AT_A_TIME);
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

  /**
   * Lands the drop and answers it: landed once its landing said every name and the folder's disk
   * was synced; when its flush was ended first, which is logged, answered in words saying the items
   * are in place and the disk did not finish saving them, its stage then removed.
   */
  private void landed(DropTransfer transfer, Drop drop, Place place, long started)
      throws InterruptedException {
    try {
      var flush = flush(drop.declared().bytes());
      var landing =
          drop.land(
              place.connection(),
              this.landing,
              new DropLanding.Bound(this.landing.later(), clock, flush));
      PtyMessage landed =
          landing.synced()
              ? new PtyMessage.DropLanded(landing.names())
              : DropLanding.unflushed(landing.names(), flush, landing.restored()).frame();
      var counts =
          "items=%d bytes=%d ms=%d hash_ms=%d wait_ms=%d lock_ms=%d flush_ms=%d%s"
              .formatted(
                  drop.declared().items(),
                  drop.bytes(),
                  TimeUnit.NANOSECONDS.toMillis(clock.getAsLong() - started),
                  TimeUnit.NANOSECONDS.toMillis(drop.hashing()),
                  TimeUnit.NANOSECONDS.toMillis(drop.waiting()),
                  TimeUnit.NANOSECONDS.toMillis(drop.locked()),
                  TimeUnit.NANOSECONDS.toMillis(drop.flushing()),
                  landing.synced() ? "" : " sync=cut");
      slots.settle(transfer, landed);
      log.line("drop-landed", place.person(), place.container(), counts);
      place.reply().accept(landed);
      if (!landing.synced()) {
        drop.cut();
      }
    } catch (Drop.Refused refused) {
      ended(transfer, drop, place, refused);
    }
  }

  /**
   * Cuts the drop and answers why, kept for a resume: as its idle watch or its run's end cut it,
   * else {@code refused}, else as stopped; true, as it settled it.
   */
  private boolean ended(DropTransfer transfer, Drop drop, Place place, Drop.Refused refused) {
    var why =
        transfer.state() == DropTransfer.State.IDLE || refused == null
            ? cut(transfer, drop)
            : refused;
    var bytes = drop.bytes();
    drop.cut();
    slots.settle(transfer, why.frame());
    log.line(
        "drop-refused " + why.kind().wire(), place.person(), place.container(), "bytes=" + bytes);
    refuse(place, why);
    return true;
  }

  /** Why a drop that was cut ended: idle, its workspace's run's words, or stopped. */
  private static Drop.Refused cut(DropTransfer transfer, Drop drop) {
    return switch (transfer.state()) {
      case IDLE -> idled();
      case UNSTAGED -> drop.stopped();
      default -> stoppedTaking();
    };
  }

  /**
   * Parks the drop for its person to resume, logged before a resume waiting for it is let in: true,
   * as it settled it.
   */
  private boolean park(DropTransfer transfer, Drop drop, Place place) {
    log.line("drop-lost", place.person(), place.container(), "bytes=" + drop.bytes());
    slots.park(transfer, () -> expire(transfer));
    return true;
  }

  private void expire(DropTransfer transfer) {
    var drop = slots.expire(transfer);
    if (drop == null) {
      return;
    }
    var bytes = drop.bytes();
    drop.cut();
    log.line("drop-expired", transfer.person(), transfer.container(), "bytes=" + bytes);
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
