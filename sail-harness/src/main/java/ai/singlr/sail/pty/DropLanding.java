/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.function.LongSupplier;

/**
 * One landing's run in the workspace ({@link FileScripts#DROP_LAND}). Its names are said under the
 * workspace's write lock, the run ended once it said nothing for its bound, as a save's run is
 * after its go: each name starts its quiet anew, so a landing of many items is never cut while it
 * moves, and one hung on a frozen disk lets go of the lock. Its flush is then waited for under no
 * lock, held to a bound of its own that fits the bytes landed ({@link Drops#flush}).
 */
final class DropLanding implements AutoCloseable {

  /**
   * How long a landing may say nothing ({@code within}) on {@code clock}, looked at by {@code
   * later}.
   */
  record Bound(DropSlots.Later later, LongSupplier clock, Duration within) {}

  /**
   * A landing's names, each as its top landed under, and whether its run synced the folder's disk
   * and removed the stage: not when its flush was ended at its bound, the items in place.
   */
  record Landed(List<String> names, boolean synced) {}

  /** At most how many names a sentence names, the rest counted. */
  static final int NAMED = 5;

  /** At most how many chars of names a sentence holds, the rest counted. */
  static final int NAMED_CHARS = 400;

  private final FileScripts.Script landing;
  private final DropSlots.Later later;
  private final List<String> names = new ArrayList<>();
  private final int count;
  private Bound bound;
  private long said;

  private DropLanding(FileScripts.Script landing, int count, Bound bound) {
    this.landing = landing;
    this.later = bound.later();
    this.count = count;
    this.bound = bound;
    this.said = bound.clock().getAsLong();
  }

  /**
   * Starts the landing of {@code fields} in {@code container}, held to {@code bound}, and reads its
   * names until it said {@code count} or ended.
   */
  static DropLanding start(
      FileScripts files, String container, List<String> fields, int count, Bound bound)
      throws IOException {
    var landing =
        new DropLanding(files.start(container, FileScripts.DROP_LAND, fields, false), count, bound);
    landing.look(bound.within());
    landing.read();
    return landing;
  }

  private void read() {
    try {
      for (var left = count; left > 0; left--) {
        var name = landing.field();
        if (name == null) {
          return;
        }
        names.add(name);
        said();
      }
    } catch (IOException broken) {
      var unused = broken;
    }
  }

  /** Whether it said every name: every item is in place. */
  boolean whole() {
    return names.size() == count;
  }

  /** The names it said, each as its top landed under. */
  List<String> names() {
    return List.copyOf(names);
  }

  /** Its run, for whoever must know whether its process outlived its end. */
  FileScripts.Script script() {
    return landing;
  }

  /**
   * Waits for its run to sync the disk and remove the stage, once every name was said, ended once
   * {@code flush} passed from now: true when it did.
   */
  boolean flushed(Bound flush) {
    flushing(flush);
    try {
      while (landing.field() != null) {
        continue;
      }
    } catch (IOException broken) {
      return false;
    }
    return landing.status() == 0;
  }

  @Override
  public void close() {
    landing.close();
  }

  /**
   * The refusal of a landing that said {@code names} of {@code count}: those named as in place, or
   * none put in place.
   */
  static Drop.Refused partly(List<String> names, int count) {
    return new Drop.Refused(
        FilesRefusal.FAILED,
        names.isEmpty()
            ? "The drop could not be put in place; nothing more was added."
            : "Only part of the drop was put in place, %d of %d: %s; the rest was not added."
                .formatted(names.size(), count, named(names)));
  }

  /**
   * The answer to a landing whose items are all in place, {@code names}, but whose flush did not
   * end within {@code flush}: not landed, as the disk did not say it holds them, and not refused as
   * nothing added.
   */
  static Drop.Refused unflushed(List<String> names, Duration flush) {
    return new Drop.Refused(
        FilesRefusal.FAILED,
        "The drop is in place (%s), but the workspace's disk did not finish saving it within %d s."
            .formatted(named(names), flush.toSeconds()));
  }

  /**
   * {@code names} as a sentence names them: at most {@link #NAMED} of them in at most {@link
   * #NAMED_CHARS} chars, the rest counted.
   */
  static String named(List<String> names) {
    var shown = new ArrayList<String>();
    var chars = 0;
    for (var name : names) {
      var one = FileNames.shown(name);
      if (shown.size() == NAMED || chars + one.length() > NAMED_CHARS) {
        break;
      }
      shown.add(one);
      chars += one.length();
    }
    var rest = names.size() - shown.size();
    return String.join(", ", shown) + (rest == 0 ? "" : " and " + rest + " more");
  }

  /** The run said a name now. */
  private synchronized void said() {
    said = bound.clock().getAsLong();
  }

  /** Its flush begins now, held to {@code flush}, looked at by the same {@code later}. */
  private synchronized void flushing(Bound flush) {
    bound = flush;
    said = flush.clock().getAsLong();
  }

  private void look(Duration after) {
    later.after(
        after,
        () -> {
          var left = left();
          if (left > 0) {
            look(Duration.ofNanos(left));
          } else {
            landing.end();
          }
        });
  }

  /**
   * How long it may still say nothing: zero once it said nothing for its bound, when it is ended; a
   * run that ended meanwhile is ended again, which does nothing.
   */
  private synchronized long left() {
    return Math.max(0, bound.within().toNanos() - (bound.clock().getAsLong() - said));
  }
}
