/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import java.util.zip.DataFormatException;
import java.util.zip.Inflater;

/**
 * One drop under way in a workspace: the entries its client sends, each checked against what it
 * declared ({@link DropDeclared}), written as a tar stream ({@link TarStream}) into its {@link
 * DropStage}; each file's bytes inflated where flagged and hashed as they pass, on the connection's
 * reading thread, while the workspace takes the last ones on a thread of its own ({@link
 * DropIntake}), once {@link DropStart} staged it. It takes its first frame once {@link #checked}
 * found no save stuck in the workspace, as the stage's own run says after it is ready. Nothing it
 * holds is visible until {@link #land}, which lands it as a write of its files connection once
 * {@link #finish} saw its stream unpacked whole: under the write lock the lock found to be the
 * host's, no save stuck, and the decision asked again. Whatever ends it otherwise, {@link #cut}
 * removes the stage. Not thread-safe: one connection's reading thread feeds it at a time; its
 * inflater and the chunk it inflates into are made by the first deflated chunk.
 */
final class Drop {

  /**
   * How a drop that cannot go on is refused, in words naming what was wrong; with the names of its
   * items in place when some are ({@link PtyMessage.DropInPlace}).
   */
  static final class Refused extends Exception {
    private final FilesRefusal kind;
    private final transient List<String> landed;

    Refused(FilesRefusal kind, String message) {
      this(kind, message, null);
    }

    Refused(FilesRefusal kind, String message, List<String> landed) {
      super(message, null, false, false);
      this.kind = kind;
      this.landed = landed == null ? null : List.copyOf(landed);
    }

    /** A drop whose frames break what it declared, or the order a tar stream is made in. */
    static Refused broken(String why) {
      return new Refused(FilesRefusal.FAILED, "The drop's frames were out of order: " + why + ".");
    }

    PtyMessage frame() {
      return landed == null
          ? new PtyMessage.FilesRefused(0, kind, getMessage())
          : new PtyMessage.DropInPlace(
              kind,
              landed.size(),
              landed.subList(0, Math.min(landed.size(), PtyMessage.DROP_NAMES)),
              getMessage());
    }

    FilesRefusal kind() {
      return kind;
    }
  }

  private final PtyMessage.DropBegin begin;
  private final DropDeclared declared;
  private final DropStage stage;
  private final DropIntake intake;
  private final DropStart.Split split;
  private final boolean askedStuck;
  private boolean checked;
  private Inflater inflater;
  private byte[] inflated;
  private DropFile open;
  private boolean repeat;
  private long entries;
  private long bytes;
  private long hashing;
  private long waiting;
  private long locked;
  private long flushing;

  Drop(
      PtyMessage.DropBegin begin,
      DropDeclared declared,
      DropStage stage,
      DropStart.Split split,
      boolean askedStuck) {
    this.begin = begin;
    this.declared = declared;
    this.stage = stage;
    this.split = split;
    this.askedStuck = askedStuck;
    this.intake = new DropIntake(stage.input());
  }

  /**
   * Before its first frame is taken, once: the stuck save its stage's run found, when it asked,
   * kept for {@code connection}'s lock, and the drop refused in that save's words while a save is
   * stuck in the workspace, so it is refused whole, before any byte; refused too when the run ended
   * before it said.
   */
  void checked(FilesConnection connection) throws Refused {
    if (checked) {
      return;
    }
    var held = stage.stuck();
    if (askedStuck) {
      connection.stuckAsked(held);
    }
    var stuck = connection.stuckSave();
    if (stuck != null) {
      throw new Refused(FilesRefusal.FAILED, stuck);
    }
    checked = true;
  }

  /** What the drop was declared: its first frame. */
  PtyMessage.DropBegin declared() {
    return begin;
  }

  /** Its first byte's split: its stage's run until it said ready, and the decision beside it. */
  DropStart.Split split() {
    return split;
  }

  /** The bytes free where it lands, when it was staged. */
  long free() {
    return stage.free();
  }

  /** Where it stands: whole entries held, and the bytes held of the next. */
  PtyMessage.DropProgress position() {
    return new PtyMessage.DropProgress(entries, open == null ? 0 : open.received());
  }

  /** Every byte of every file it has taken so far. */
  long bytes() {
    return bytes;
  }

  /** How long, in nanoseconds, its bytes took to inflate and hash on the reading thread. */
  long hashing() {
    return hashing;
  }

  /** How long, in nanoseconds, the reading thread waited for the workspace to take its bytes. */
  long waiting() {
    return waiting;
  }

  /**
   * Its times as a landing's log line says them, in milliseconds: its bytes' inflating and hashing,
   * the wait for the workspace to take them, the workspace's write lock its landing held and its
   * flush once that lock was let go.
   */
  String times() {
    return "hash_ms=%d wait_ms=%d lock_ms=%d flush_ms=%d"
        .formatted(
            TimeUnit.NANOSECONDS.toMillis(hashing),
            TimeUnit.NANOSECONDS.toMillis(waiting),
            TimeUnit.NANOSECONDS.toMillis(locked),
            TimeUnit.NANOSECONDS.toMillis(flushing));
  }

  /**
   * Continues after a lost connection: the client sends the entry under way again, then its bytes
   * from {@link #position}.
   */
  void resumed() {
    repeat = open != null;
  }

  /** Takes the next entry: refused unless it is one the drop declared, in an order tar can make. */
  void entry(PtyMessage.DropEntry entry) throws Refused, InterruptedException {
    if (repeat) {
      repeat = false;
      if (!entry.equals(open.entry())) {
        throw Refused.broken("the entry sent again on resuming is not the one under way");
      }
      return;
    }
    if (open != null) {
      throw Refused.broken("an entry came before the last file's end");
    }
    declared.take(entry);
    if (!entry.folder() && (entry.size() < 0 || entry.size() > begin.bytes() - bytes)) {
      throw Refused.broken("a file is larger than the drop's bytes left");
    }
    pass(TarStream.header(entry));
    if (entry.folder()) {
      entries++;
      return;
    }
    open = new DropFile(entry);
  }

  /** Takes the next bytes of the file under way, inflated where flagged. */
  void bytes(PtyMessage.DropBytes chunk) throws Refused, InterruptedException {
    if (open == null || repeat) {
      throw Refused.broken("bytes came with no file under way");
    }
    var started = System.nanoTime();
    var raw = open.take(chunk.deflated() ? inflate(chunk.bytes()) : chunk.bytes());
    hashing += System.nanoTime() - started;
    pass(raw);
    bytes += raw.length;
  }

  /** Ends the file under way: refused when its bytes came short or are not the digest said. */
  void fileEnd(PtyMessage.DropFileEnd end) throws Refused, InterruptedException {
    if (open == null || repeat) {
      throw Refused.broken("a file ended before all its bytes came");
    }
    open.end(end);
    pass(new byte[TarStream.padding(open.entry().size())]);
    open = null;
    entries++;
  }

  /**
   * Ends the stream once every entry came, and waits for the workspace to take its last pieces and
   * unpack it whole: refused, nothing landed, when it did not; a workspace that takes nothing more
   * holds it until the idle watch stops its run.
   */
  void finish() throws Refused, InterruptedException {
    if (open != null
        || entries != begin.items()
        || bytes != begin.bytes()
        || !declared.everyTop()) {
      throw Refused.broken("the drop ended before every entry it declared came");
    }
    pass(TarStream.end());
    try {
      intake.finish();
    } catch (IOException stopped) {
      throw stage.stopped();
    }
    stage.staged();
  }

  /**
   * As a write of {@code connection}'s under the workspace's write lock, renames each top-level
   * item of the stream {@link #finish} saw whole into place, its run ended once it said nothing for
   * {@code bound}, so the lock is always let go; the lock let go once it said every name, it waits
   * for the folder's disk to be synced once, under no lock, ended once {@code flush} passed: the
   * names each landed under, and whether the disk was synced. Refused, nothing landed, when the
   * lock is no longer the host's, a save is stuck in the workspace, or the person may no longer
   * change it; refused naming what is in place when its run said fewer names.
   */
  DropLanding.Landed land(
      FilesConnection connection, DropLanding.Bound bound, DropLanding.Bound flush)
      throws Refused, InterruptedException {
    var writes = connection.writes();
    DropLanding landing;
    writes.lock().lockInterruptibly();
    var lockedAt = System.nanoTime();
    try {
      if (writes.current().get() != writes.lock()) {
        throw new Refused(
            FilesRefusal.FAILED, "The workspace's files were closed meanwhile; drop again.");
      }
      var stuck = connection.stuckSave();
      if (stuck != null) {
        throw new Refused(FilesRefusal.FAILED, stuck);
      }
      DropStart.permitted(connection);
      landing = stage.land(begin.tops(), bound, connection);
    } finally {
      writes.lock().unlock();
      locked = System.nanoTime() - lockedAt;
      endInflater();
    }
    var flushedAt = System.nanoTime();
    try {
      return stage.flushed(landing, flush);
    } finally {
      flushing = System.nanoTime() - flushedAt;
    }
  }

  /**
   * Asks again, once the drop landed as {@code names} in a session's drops folder, whether its
   * session or chat is still its person's to drop into ({@code session}), as the end of either
   * removes the folder once and may have before the drop put anything there. Ended, the folder is
   * removed, so nothing waits for a sweep. Not read is not ended: only what this drop landed is
   * removed, and what the folder held before stays.
   *
   * @throws Refused when it is not, saying which
   */
  void stillItsSessions(Function<String, DropGate> session, List<String> names) throws Refused {
    var gate = begin.session().isBlank() ? DropGate.OPEN : session.apply(begin.session());
    if (gate == DropGate.CLOSED) {
      stage.forget();
      throw new Refused(FilesRefusal.NOT_PERMITTED, Drops.SESSION_ENDED);
    }
    if (gate == DropGate.UNREAD) {
      stage.unland(names);
      throw new Refused(FilesRefusal.FAILED, Drops.SESSION_UNREAD);
    }
  }

  /**
   * Ends the drop: its run ended first, so a write into it that waits on a workspace taking nothing
   * fails and lets go, then its stream cut and its stage removed. Nothing of it is left.
   */
  void cut() {
    stage.remove();
    intake.stop();
    endInflater();
  }

  /**
   * Stops the drop from any thread: its workspace's run ended, so its reading thread, waiting on
   * the workspace or not, finds it stopped and cuts it.
   */
  void stop() {
    stage.kill();
  }

  /**
   * Runs {@code written} after each write of its bytes into its workspace, and {@code ended} once
   * its workspace's run has ended, however it ended.
   */
  void watched(Runnable written, Runnable ended) {
    intake.onWritten(written);
    stage.onEnd(ended);
  }

  /** Why its workspace stopped taking it, in what the workspace's run said. */
  Refused stopped() {
    return stage.stopped();
  }

  /** {@code deflated}, a whole chunk's deflate, inflated: refused when it is not one. */
  private byte[] inflate(byte[] deflated) throws Refused {
    if (inflater == null) {
      inflater = new Inflater(true);
      inflated = new byte[PtyMessage.DROP_CHUNK];
    }
    inflater.reset();
    inflater.setInput(deflated);
    try {
      var length = inflater.inflate(inflated);
      if (!inflater.finished() || inflater.getRemaining() != 0) {
        throw Refused.broken("a deflated chunk was not whole, or held more than a chunk");
      }
      return Arrays.copyOf(inflated, length);
    } catch (DataFormatException corrupt) {
      throw Refused.broken("a deflated chunk was not deflate");
    }
  }

  private void endInflater() {
    if (inflater != null) {
      inflater.end();
    }
  }

  private void pass(byte[] piece) throws Refused, InterruptedException {
    var started = System.nanoTime();
    try {
      intake.put(piece);
    } catch (IOException stopped) {
      throw stage.stopped();
    } finally {
      waiting += System.nanoTime() - started;
    }
  }
}
