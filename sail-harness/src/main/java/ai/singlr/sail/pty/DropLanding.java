/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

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
   * A landing's names, each as its top landed under, and whether its run synced what it landed: not
   * when its flush failed or was ended at its bound, the items in place; {@code unsaved} then names
   * each path its run said it could not sync, none when it said none.
   */
  record Landed(List<String> names, boolean synced, List<String> unsaved) {

    Landed {
      names = List.copyOf(names);
      unsaved = List.copyOf(unsaved);
    }
  }

  /**
   * What a landing ended before it said every name said: the names it said, each as its top landed
   * under; the name it said it was about to take, an item's rename to it not yet said done (null
   * when none); and whether it ended as every name its next item could take was taken.
   */
  record Cut(List<String> said, String taking, boolean crowded) {

    /** A landing that said nothing. */
    static final Cut NONE = new Cut(List.of(), null, false);

    Cut {
      said = List.copyOf(said);
    }
  }

  private final FileScripts.Script landing;
  private final DropSlots.Later later;
  private final List<String> names = new ArrayList<>();
  private final int count;
  private final List<String> unsaved = new ArrayList<>();
  private Bound bound;
  private long said;
  private String taking;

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
      while (names.size() < count) {
        var field = landing.field();
        if (field == null || field.isEmpty() && taking == null) {
          return;
        }
        if (field.isEmpty()) {
          names.add(taking);
          taking = null;
          said();
        } else {
          taking = field;
        }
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

  /**
   * What it said, ended before it said every name; whether every name was taken is asked of its run
   * only when its process ended ({@code held} false).
   */
  Cut cut(boolean held) {
    return new Cut(names, taking, !held && landing.status() == FileScripts.EXISTS);
  }

  /** Its run, for whoever must know whether its process outlived its end. */
  FileScripts.Script script() {
    return landing;
  }

  /**
   * Waits for its run to say it synced what it landed, once every name was said, then to remove the
   * stage, ended once {@code flush} passed from now: true when it said {@code synced}, so a removal
   * of the stage that outlasts the bound, cut, never makes a landing unsaved (the sweep takes what
   * it left); otherwise each {@code unsaved} pair names a path it could not sync ({@link
   * #unsaved}), unambiguous even for an item literally named {@code synced} or {@code unsaved}.
   */
  boolean flushed(Bound flush) {
    flushing(flush);
    var synced = false;
    try {
      var tag = landing.field();
      if ("synced".equals(tag)) {
        synced = true;
        while (landing.field() != null) {
          continue;
        }
      } else {
        while ("unsaved".equals(tag)) {
          var path = landing.field();
          if (path == null) {
            break;
          }
          unsaved.add(path);
          tag = landing.field();
        }
      }
    } catch (IOException cut) {
      var unused = cut;
    }
    return synced;
  }

  /** Each path its run said it could not sync, as it is under the folder; none once it synced. */
  List<String> unsaved() {
    return List.copyOf(unsaved);
  }

  @Override
  public void close() {
    landing.close();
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
