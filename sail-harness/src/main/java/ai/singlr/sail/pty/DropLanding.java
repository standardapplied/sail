/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.HashSet;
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
   * A landing's names, each as its top landed under, and whether its run synced the folder's disk:
   * not when its flush failed or was ended at its bound, the items in place, and then what the
   * stage's removal put back.
   */
  record Landed(List<String> names, boolean synced, DropStage.Restored restored) {}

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
   * Waits for its run to say it synced the disk, once every name was said, then to remove the
   * stage, ended once {@code flush} passed from now: true when it said it synced, so a removal of
   * what was replaced that outlasts the bound, cut, never makes a landing unsaved (the sweep takes
   * what it left).
   */
  boolean flushed(Bound flush) {
    flushing(flush);
    try {
      if (!"synced".equals(landing.field())) {
        return false;
      }
    } catch (IOException broken) {
      return false;
    }
    try {
      while (landing.field() != null) {
        continue;
      }
    } catch (IOException cut) {
      var unused = cut;
    }
    return true;
  }

  @Override
  public void close() {
    landing.close();
  }

  /**
   * The answer to a landing that said {@code said} of {@code count}: those named as in place, with
   * each item its stage's removal ({@code restored}) found had taken its name before the landing
   * said so, and what that removal put back; when its process outlived its end ({@code held}), the
   * rest may still be put in place, and what it replaced is put back later. A landing that put
   * nothing in place and has ended is refused, nothing added; one that put every item in place was
   * cut before its disk saved them.
   */
  static Drop.Refused partly(
      List<String> said, int count, boolean held, DropStage.Restored restored) {
    var names = inPlace(said, restored);
    var part =
        "Only part of the drop was put in place, %d of %d%s; "
            .formatted(names.size(), count, names.isEmpty() ? "" : ": " + named(names));
    if (held) {
      return new Drop.Refused(
          FilesRefusal.PARTLY,
          part
              + "the rest may still be put in place, as its landing has not ended. Any file it was"
              + " replacing is kept, and put back before the next drop.",
          names);
    }
    if (names.isEmpty()) {
      return new Drop.Refused(
          FilesRefusal.FAILED,
          "The drop could not be put in place; nothing more was added." + said(restored));
    }
    if (names.size() == count) {
      return new Drop.Refused(
          FilesRefusal.UNFLUSHED,
          "The drop is in place (%s), but its landing was cut before the workspace's disk saved it."
                  .formatted(named(names))
              + said(restored),
          names);
    }
    return new Drop.Refused(
        FilesRefusal.PARTLY, part + "the rest was not added." + said(restored), names);
  }

  /**
   * The names {@code said}, then each item {@code restored} found had taken its name unsaid: a
   * landing cut between an item's rename and its saying the name.
   */
  private static List<String> inPlace(List<String> said, DropStage.Restored restored) {
    var names = new ArrayList<>(said);
    var known = new HashSet<>(said);
    for (var moved : restored.moved()) {
      if (moved.landed() && known.add(moved.was())) {
        names.add(moved.was());
      }
    }
    return names;
  }

  /**
   * The answer to a landing whose items are all in place, {@code names}, but whose disk did not say
   * it saved them within {@code flush}: not landed, and not refused as nothing added; with what its
   * stage's removal put back.
   */
  static Drop.Refused unflushed(List<String> names, Duration flush, DropStage.Restored restored) {
    return new Drop.Refused(
        FilesRefusal.UNFLUSHED,
        "The drop is in place (%s), but the workspace's disk did not finish saving it within %d s."
                .formatted(named(names), flush.toSeconds())
            + said(restored),
        names);
  }

  /**
   * What a stage's removal put back, as sentences after an answer's: each original now beside its
   * name, beside the item that replaced it or what else took the name, at most {@link #NAMED} in at
   * most {@link #NAMED_CHARS} chars of names, the rest counted; and those kept in the stage, which
   * the next drop puts back first.
   */
  static String said(DropStage.Restored restored) {
    var said = new StringBuilder();
    var shown = 0;
    var chars = 0;
    for (var moved : restored.moved()) {
      var was = FileNames.shown(moved.was());
      var now = FileNames.shown(moved.now());
      chars += was.length() + now.length();
      if (shown == NAMED || chars > NAMED_CHARS) {
        break;
      }
      said.append(
          moved.landed()
              ? " Your old %s is now %s, beside the %s the drop put in its place."
                  .formatted(was, now, was)
              : " %s was in the way of putting your old %s back; it is now %s."
                  .formatted(was, was, now));
      shown++;
    }
    var rest = restored.moved().size() - shown;
    if (rest > 0) {
      said.append(" %d more of your old files are now beside their names.".formatted(rest));
    }
    if (!restored.kept().isEmpty()) {
      said.append(
          " Your old %s could not be put back, so Sail keeps %s in %s and puts %s back before the next drop."
              .formatted(
                  named(restored.kept()),
                  restored.kept().size() == 1 ? "it" : "them",
                  FileNames.shown(restored.gone()),
                  restored.kept().size() == 1 ? "it" : "them"));
    }
    return said.toString();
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
