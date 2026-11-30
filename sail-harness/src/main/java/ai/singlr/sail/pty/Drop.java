/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.time.Duration;
import java.util.Arrays;
import java.util.concurrent.CompletableFuture;
import java.util.function.LongSupplier;
import java.util.function.Predicate;
import java.util.zip.DataFormatException;
import java.util.zip.Inflater;

/**
 * One drop under way in a workspace: the entries its client sends, each checked against what it
 * declared ({@link DropDeclared}), written as a tar stream ({@link TarStream}) into its {@link
 * DropStage}; each file's bytes inflated where flagged and hashed as they pass, on the connection's
 * reading thread, while the workspace takes the last ones on a thread of its own ({@link
 * DropIntake}). It takes its first frame once {@link #checked} found no save stuck in the
 * workspace, as the stage's own run says after it is ready. Nothing it holds is visible until
 * {@link #land}, which lands it as a write of its files connection once {@link #finish} saw its
 * stream unpacked whole: under the write lock the lock found to be the host's, no save stuck, and
 * the decision asked again. Whatever ends it otherwise, {@link #cut} removes the stage. Not
 * thread-safe: one connection's reading thread feeds it at a time; its inflater and the chunk it
 * inflates into are made by the first deflated chunk.
 */
final class Drop {

  /** How a drop that cannot go on is refused, in words naming what was wrong. */
  static final class Refused extends Exception {
    private final FilesRefusal kind;

    Refused(FilesRefusal kind, String message) {
      super(message, null, false, false);
      this.kind = kind;
    }

    /** A drop whose frames break what it declared, or the order a tar stream is made in. */
    static Refused broken(String why) {
      return new Refused(FilesRefusal.FAILED, "The drop's frames were out of order: " + why + ".");
    }

    PtyMessage.FilesRefused frame() {
      return new PtyMessage.FilesRefused(0, kind, getMessage());
    }

    FilesRefusal kind() {
      return kind;
    }
  }

  private final PtyMessage.DropBegin begin;
  private final DropDeclared declared;
  private final DropStage stage;
  private final DropIntake intake;
  private final long staging;
  private final long asking;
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

  private Drop(
      PtyMessage.DropBegin begin,
      DropDeclared declared,
      DropStage stage,
      long staging,
      long asking,
      boolean askedStuck) {
    this.begin = begin;
    this.declared = declared;
    this.stage = stage;
    this.staging = staging;
    this.asking = asking;
    this.askedStuck = askedStuck;
    this.intake = new DropIntake(stage.input());
  }

  /** The person's decision as a begin asked it: why it refused, null when it did not; how long. */
  private record Asked(Refused refused, long nanos) {}

  /**
   * Checks {@code begin} whole and stages it, a write of {@code connection}'s: refused when a name,
   * a count or a size is one a drop does not make, when the folder is not one in the home, when the
   * person may no longer change the workspace, or when the disk has no room for its bytes. The
   * person's decision is asked while the stage's one run makes the stage, so a drop's first byte
   * waits for one exec and the slower of the two, not both; it is answered once both ended, each
   * timed on {@code clock}, in nanoseconds. The run asks the workspace for a stuck save (once for
   * its lock) after it said it is ready, which {@link #checked} reads. {@code session} says whether
   * a session's drops folder is the person's own, asked only for a drop into one.
   */
  static Drop begin(
      PtyMessage.DropBegin begin,
      FilesConnection connection,
      Predicate<String> session,
      LongSupplier clock)
      throws Refused {
    var files = connection.files();
    var folder = DropStage.folder(begin, files, session);
    var declared = DropDeclared.of(begin);
    var started = clock.getAsLong();
    var asking =
        CompletableFuture.supplyAsync(
            () -> asked(connection, clock),
            ask -> Thread.ofVirtual().name("pty-drop-ask").start(ask));
    DropStage stage;
    long staging;
    FilesConnection.StuckAsk stuck;
    Asked asked;
    try {
      stuck = connection.stuckUnasked();
      stage =
          DropStage.open(
              files,
              connection.container(),
              folder,
              begin.bytes(),
              !begin.session().isBlank(),
              stuck);
      staging = clock.getAsLong() - started;
    } finally {
      asked = asking.join();
    }
    if (asked.refused() != null) {
      stage.remove();
      throw asked.refused();
    }
    return new Drop(begin, declared, stage, staging, asked.nanos(), stuck != null);
  }

  /**
   * The person's decision, asked while the drop is staged, and how long it took on {@code clock}.
   */
  private static Asked asked(FilesConnection connection, LongSupplier clock) {
    var started = clock.getAsLong();
    try {
      permitted(connection);
      return new Asked(null, clock.getAsLong() - started);
    } catch (Refused refused) {
      return new Asked(refused, clock.getAsLong() - started);
    }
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

  /**
   * Refused unless {@code connection}'s person may still change its workspace's files, the
   * workspace's decision asked now: as a drop begins, resumes, and lands.
   */
  static void permitted(FilesConnection connection) throws Refused {
    PtyMessage.Err refusal;
    try {
      refusal = connection.writes().gate().refusal();
    } catch (IOException | RuntimeException unasked) {
      throw new Refused(
          FilesRefusal.FAILED,
          "Sail could not ask whether you may still change the workspace's files; try again.");
    }
    if (refusal != null) {
      throw new Refused(FilesRefusal.NOT_PERMITTED, refusal.reason());
    }
  }

  /** What the drop was declared: its first frame. */
  PtyMessage.DropBegin declared() {
    return begin;
  }

  /** How long, in nanoseconds, its stage's run took to say it was ready. */
  long staging() {
    return staging;
  }

  /** How long, in nanoseconds, the person's decision took to answer while it was staged. */
  long asking() {
    return asking;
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
   * item of the stream {@link #finish} saw whole into place and syncs the folder once: the names
   * each landed under, its run ended once it said nothing for {@code bound} on {@code clock},
   * looked at by {@code later}, so the lock is always let go. Refused, nothing landed, when the
   * lock is no longer the host's, a save is stuck in the workspace, or the person may no longer
   * change it.
   */
  DropStage.Landed land(
      FilesConnection connection, DropSlots.Later later, LongSupplier clock, Duration bound)
      throws Refused, InterruptedException {
    var writes = connection.writes();
    writes.lock().lockInterruptibly();
    try {
      if (writes.current().get() != writes.lock()) {
        throw new Refused(
            FilesRefusal.FAILED, "The workspace's files were closed meanwhile; drop again.");
      }
      var stuck = connection.stuckSave();
      if (stuck != null) {
        throw new Refused(FilesRefusal.FAILED, stuck);
      }
      permitted(connection);
      return stage.land(begin.tops(), later, clock, bound);
    } finally {
      writes.lock().unlock();
      endInflater();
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

  /** Runs {@code then} after each write of its bytes into its workspace. */
  void onWritten(Runnable then) {
    intake.onWritten(then);
  }

  /** Runs {@code then} once its workspace's run has ended, however it ended. */
  void onEnd(Runnable then) {
    stage.onEnd(then);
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
