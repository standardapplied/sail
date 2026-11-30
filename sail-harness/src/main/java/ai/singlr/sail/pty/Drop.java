/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.function.Predicate;
import java.util.zip.Inflater;

/**
 * One drop under way in a workspace: the entries its client sends, each checked against what it
 * declared ({@link DropDeclared}), written as a tar stream ({@link TarStream}) into its {@link
 * DropStage}; each file's bytes inflated where flagged and hashed as they pass, on the connection's
 * reading thread, while the workspace takes the last ones on a thread of its own ({@link
 * DropIntake}). Nothing it holds is visible until {@link #land}, which lands it as a write of its
 * files connection: the workspace asked once for a stuck save before it is staged, and under the
 * write lock the lock found to be the host's, no save stuck, and the decision asked again. Whatever
 * ends it otherwise, {@link #cut} removes the stage. Not thread-safe: one connection's reading
 * thread feeds it at a time.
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
  private final Inflater inflater = new Inflater(true);
  private final byte[] inflated = new byte[PtyMessage.DROP_CHUNK];
  private DropFile open;
  private boolean repeat;
  private long entries;
  private long bytes;
  private long hashing;
  private long waiting;

  private Drop(PtyMessage.DropBegin begin, DropDeclared declared, DropStage stage) {
    this.begin = begin;
    this.declared = declared;
    this.stage = stage;
    this.intake = new DropIntake(stage.input());
  }

  /**
   * Checks {@code begin} whole and stages it, a write of {@code connection}'s: refused when a name,
   * a count or a size is one a drop does not make, when the folder is not one in the home, when the
   * person may no longer change the workspace, when the workspace cannot say whether a save is
   * stuck there, or when the disk has no room for its bytes. The person's decision and the stuck
   * save are asked while the stage is made, so a drop's first byte waits for the slower of the two,
   * not both; it is answered once both ended. {@code session} says whether a session's drops folder
   * is the person's own, asked only for a drop into one.
   */
  static Drop begin(
      PtyMessage.DropBegin begin, FilesConnection connection, Predicate<String> session)
      throws Refused {
    var files = connection.files();
    var folder = DropStage.folder(begin, files, session);
    var declared = DropDeclared.of(begin);
    var asking =
        CompletableFuture.supplyAsync(
            () -> asked(connection), ask -> Thread.ofVirtual().name("pty-drop-ask").start(ask));
    DropStage stage;
    Refused refused;
    try {
      stage =
          DropStage.open(
              files, connection.container(), folder, begin.bytes(), !begin.session().isBlank());
    } finally {
      refused = asking.join();
    }
    if (refused != null) {
      stage.remove();
      throw refused;
    }
    return new Drop(begin, declared, stage);
  }

  /**
   * Whether the drop may be staged, asked while it is: the person's decision, then a stuck save;
   * null when it may.
   */
  private static Refused asked(FilesConnection connection) {
    try {
      permitted(connection);
    } catch (Refused refused) {
      return refused;
    }
    var unasked = connection.askedOnce();
    return unasked == null ? null : new Refused(FilesRefusal.FAILED, unasked);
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
    open = new DropFile(entry, inflater, inflated);
  }

  /** Takes the next bytes of the file under way, inflated where flagged. */
  void bytes(PtyMessage.DropBytes chunk) throws Refused, InterruptedException {
    if (open == null || repeat) {
      throw Refused.broken("bytes came with no file under way");
    }
    var started = System.nanoTime();
    var raw = open.take(chunk);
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
   * Ends the stream once every entry came, then, as a write of {@code connection}'s under the
   * workspace's write lock, renames each top-level item into place and syncs the folder once: the
   * names each landed under. Refused, nothing landed, when the lock is no longer the host's, a save
   * is stuck in the workspace, or the person may no longer change it.
   */
  List<String> land(FilesConnection connection) throws Refused, InterruptedException {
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
      return stage.land(begin.tops());
    } finally {
      writes.lock().unlock();
      inflater.end();
    }
  }

  /**
   * Ends the drop: its run ended first, so a write into it that waits on a workspace taking nothing
   * fails and lets go, then its stream cut and its stage removed. Nothing of it is left.
   */
  void cut() {
    stage.remove();
    intake.stop();
    inflater.end();
  }

  /**
   * Stops the drop from any thread: its workspace's run ended, so its reading thread, waiting on
   * the workspace or not, finds it stopped and cuts it.
   */
  void stop() {
    stage.kill();
  }

  /** Runs {@code then} once its workspace's run has ended, however it ended. */
  void onEnd(Runnable then) {
    stage.onEnd(then);
  }

  /** Why its workspace stopped taking it, in what the workspace's run said. */
  Refused stopped() {
    return stage.stopped();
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
