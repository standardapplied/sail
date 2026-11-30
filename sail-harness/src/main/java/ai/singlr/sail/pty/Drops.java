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
import java.util.Comparator;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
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

  /**
   * One drop, from its admission to its last answer kept: whose it is, the connection serving it
   * (none while it waits to be resumed), and how it ended. Its fields are guarded by the drops'
   * map, but for the reading thread's own marks.
   */
  private static final class Transfer {
    final String id;
    final String person;
    final String container;
    Drop drop;
    ReadableByteChannel serving;
    CompletableFuture<Void> given = new CompletableFuture<>();
    CompletableFuture<Void> cut;
    PtyMessage ended;
    long order;
    volatile long moved;
    volatile boolean landing;
    volatile boolean idle;
    volatile boolean unstaged;

    Transfer(String id, String person, String container, ReadableByteChannel serving) {
      this.id = id;
      this.person = person;
      this.container = container;
      this.serving = serving;
    }

    boolean underWay() {
      return ended == null;
    }
  }

  /** Writes one log line: its event, the person, the workspace, and its counts. */
  @FunctionalInterface
  interface Log {
    void line(String event, String person, String container, String counts);
  }

  private final Duration resumable;
  private final Duration idle;
  private final LongSupplier clock;
  private final Log log;
  private final Map<String, Transfer> transfers = new HashMap<>();
  private final SecureRandom random = new SecureRandom();
  private long endings;

  Drops(Duration resumable, Duration idle, LongSupplier clock, Log log) {
    this.resumable = resumable;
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
    Transfer transfer = null;
    try {
      transfer = admit(place, in);
      Drop.permitted(place.connection());
      var drop = Drop.begin(begin, place.connection(), place.session());
      synchronized (transfers) {
        transfer.drop = drop;
      }
    } catch (Drop.Refused refused) {
      if (transfer != null) {
        forget(transfer);
      }
      log.line(
          "drop-refused " + refused.kind().wire(), place.person(), place.container(), "bytes=0");
      refuse(place, refused);
      return;
    } catch (RuntimeException crashed) {
      forget(transfer);
      throw crashed;
    }
    place.reply().accept(new PtyMessage.DropReady(transfer.id, transfer.drop.free()));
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
      PtyMessage answer = null;
      ReadableByteChannel old = null;
      CompletableFuture<Void> given = null;
      Transfer resumed;
      synchronized (transfers) {
        resumed = transfers.get(m.transfer());
        if (resumed == null
            || !resumed.container.equals(place.container())
            || !resumed.person.equals(place.person())) {
          answer = new Drop.Refused(FilesRefusal.NOT_RESUMABLE, UNRESUMABLE).frame();
        } else if (!resumed.underWay()) {
          answer = resumed.ended;
        } else if (resumed.serving != null) {
          old = resumed.serving;
          given = resumed.given;
        } else {
          resumed.cut.cancel(false);
          resumed.serving = in;
          resumed.given = new CompletableFuture<>();
          resumed.idle = false;
        }
      }
      if (answer != null) {
        place.reply().accept(answer);
        return;
      }
      if (old == null) {
        resumed.drop.resumed();
        place.reply().accept(resumed.drop.position());
        serve(resumed, in, place, clock.getAsLong());
        return;
      }
      close(old);
      awaitGiven(given);
    }
  }

  /** How many drops the host has under way, waiting ones among them. */
  int underWay() {
    synchronized (transfers) {
      return (int) transfers.values().stream().filter(Transfer::underWay).count();
    }
  }

  private void serve(Transfer transfer, ReadableByteChannel in, Place place, long started)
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
  private void served(Transfer transfer, ReadableByteChannel in, Place place, long started) {
    var settled = false;
    transfer.moved = started;
    watch(transfer, in, idle.toNanos());
    transfer.drop.onEnd(() -> unstaged(transfer, in));
    try {
      settled = stream(transfer, in, place, started);
    } catch (Drop.Refused refused) {
      settled = ended(transfer, place, transfer.idle ? idled() : refused);
    } catch (PtyWire.Corrupt corrupt) {
      settled = ended(transfer, place, transfer.idle ? idled() : unreadable());
    } catch (IOException lost) {
      if (transfer.idle) {
        settled = ended(transfer, place, idled());
      } else if (transfer.unstaged) {
        settled = ended(transfer, place, transfer.drop.stopped());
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
  private boolean stream(Transfer transfer, ReadableByteChannel in, Place place, long started)
      throws Drop.Refused, IOException, InterruptedException {
    var drop = transfer.drop;
    var said = drop.bytes();
    var at = clock.getAsLong();
    while (true) {
      switch (PtyWire.read(in)) {
        case PtyMessage.DropEntry entry -> drop.entry(entry);
        case PtyMessage.DropBytes chunk -> drop.bytes(chunk);
        case PtyMessage.DropFileEnd end -> drop.fileEnd(end);
        case PtyMessage.DropEnd end -> {
          synchronized (transfers) {
            if (transfer.idle) {
              throw idled();
            }
            transfer.landing = true;
          }
          landed(transfer, place, started);
          return true;
        }
        case PtyMessage.DropCancel cancel -> {
          drop.cut();
          forget(transfer);
          log.line("drop-cancelled", place.person(), place.container(), "bytes=" + drop.bytes());
          return true;
        }
        default ->
            throw new Drop.Refused(
                FilesRefusal.FAILED, "A drop's connection carries drop frames alone.");
      }
      var now = clock.getAsLong();
      transfer.moved = now;
      if (drop.bytes() - said >= PROGRESS_BYTES || now - at >= PROGRESS_EVERY.toNanos()) {
        place.reply().accept(drop.position());
        said = drop.bytes();
        at = now;
      }
    }
  }

  private void landed(Transfer transfer, Place place, long started) throws InterruptedException {
    var drop = transfer.drop;
    try {
      var landed = new PtyMessage.DropLanded(drop.land(place.connection()));
      settle(transfer, landed);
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
  private boolean ended(Transfer transfer, Place place, Drop.Refused refused) {
    transfer.drop.cut();
    settle(transfer, refused.frame());
    log.line(
        "drop-refused " + refused.kind().wire(),
        place.person(),
        place.container(),
        "bytes=" + transfer.drop.bytes());
    refuse(place, refused);
    return true;
  }

  /**
   * Its last answer kept for {@link #resumable}, a person's last {@link #PER_PERSON} alone, and
   * whoever waits to take it over let in.
   */
  private void settle(Transfer transfer, PtyMessage answer) {
    synchronized (transfers) {
      transfer.ended = answer;
      transfer.order = ++endings;
      transfer.serving = null;
      transfer.given.complete(null);
      transfers.values().stream()
          .filter(kept -> !kept.underWay() && kept.person.equals(transfer.person))
          .sorted(Comparator.comparingLong((Transfer kept) -> kept.order).reversed())
          .skip(PER_PERSON)
          .toList()
          .forEach(evicted -> transfers.remove(evicted.id));
    }
    later(resumable.toNanos(), () -> forget(transfer));
  }

  /** Waits for its person to resume it, for {@link #resumable}: true, as it settled it. */
  private boolean park(Transfer transfer, Place place) {
    synchronized (transfers) {
      transfer.serving = null;
      transfer.cut = later(resumable.toNanos(), () -> expire(transfer));
      transfer.given.complete(null);
    }
    log.line("drop-lost", place.person(), place.container(), "bytes=" + transfer.drop.bytes());
    return true;
  }

  private void expire(Transfer transfer) {
    synchronized (transfers) {
      if (transfers.get(transfer.id) != transfer
          || transfer.serving != null
          || !transfer.underWay()) {
        return;
      }
      transfers.remove(transfer.id);
    }
    transfer.drop.cut();
    log.line("drop-expired", transfer.person, transfer.container, "bytes=" + transfer.drop.bytes());
  }

  /**
   * Cuts the drop {@code in} serves once it moved no bytes for {@link #idle}, from its client or
   * into its workspace, and is not landing: its connection closed and its workspace's run ended, so
   * its reading wakes wherever it waits, and refuses it as idle.
   */
  private void watch(Transfer transfer, ReadableByteChannel in, long after) {
    later(
        after,
        () -> {
          long quiet;
          synchronized (transfers) {
            if (transfer.serving != in || transfer.landing) {
              return;
            }
            quiet = clock.getAsLong() - transfer.moved;
            if (quiet >= idle.toNanos()) {
              transfer.idle = true;
            }
          }
          if (!transfer.idle) {
            watch(transfer, in, idle.toNanos() - quiet);
            return;
          }
          close(in);
          transfer.drop.stop();
        });
  }

  /**
   * The drop's workspace run ended while {@code in} serves it and before it landed (a full disk, a
   * stopped workspace): its connection is closed, so its reading, waiting on its client, wakes and
   * refuses it in the run's words at once.
   */
  private void unstaged(Transfer transfer, ReadableByteChannel in) {
    synchronized (transfers) {
      if (transfer.serving != in || transfer.landing) {
        return;
      }
      transfer.unstaged = true;
    }
    close(in);
  }

  private void forget(Transfer transfer) {
    if (transfer == null) {
      return;
    }
    synchronized (transfers) {
      transfers.remove(transfer.id, transfer);
      transfer.given.complete(null);
    }
  }

  private Transfer admit(Place place, ReadableByteChannel in) throws Drop.Refused {
    synchronized (transfers) {
      var under = transfers.values().stream().filter(Transfer::underWay).toList();
      if (under.size() >= UNDER_WAY) {
        throw new Drop.Refused(
            FilesRefusal.BUSY,
            "The runner has "
                + UNDER_WAY
                + " drops under way, the most it takes; try again in a moment.");
      }
      if (under.stream().filter(drop -> drop.person.equals(place.person())).count() >= PER_PERSON) {
        throw new Drop.Refused(
            FilesRefusal.BUSY,
            "You have "
                + PER_PERSON
                + " drops under way, the most one person may; drop again once one has ended.");
      }
      var transfer =
          new Transfer(HexFormat.of().formatHex(token()), place.person(), place.container(), in);
      transfers.put(transfer.id, transfer);
      return transfer;
    }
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

  private static CompletableFuture<Void> later(long nanos, Runnable then) {
    return CompletableFuture.runAsync(
        then, CompletableFuture.delayedExecutor(nanos, TimeUnit.NANOSECONDS));
  }

  private static void close(ReadableByteChannel channel) {
    try {
      channel.close();
    } catch (IOException closed) {
      var unused = closed;
    }
  }

  private static void awaitGiven(CompletableFuture<Void> given) throws InterruptedException {
    try {
      given.get();
    } catch (ExecutionException never) {
      throw new IllegalStateException(never);
    }
  }

  private byte[] token() {
    var bytes = new byte[16];
    random.nextBytes(bytes);
    return bytes;
  }
}
