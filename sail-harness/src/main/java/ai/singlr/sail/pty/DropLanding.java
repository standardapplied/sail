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
import java.util.Locale;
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
   * not when its flush failed or was ended at its bound, the items in place.
   */
  record Landed(List<String> names, boolean synced) {}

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

  /** A count of what a stage still holds that the workspace did not say. */
  static final int UNKNOWN = -1;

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
   * Waits for its run to say it synced the disk, once every name was said, then to remove the
   * stage, ended once {@code flush} passed from now: true when it said it synced, so a removal of
   * the stage that outlasts the bound, cut, never makes a landing unsaved (the sweep takes what it
   * left).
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
   * The answer to a landing into {@code folder} ended before it said every name, as it said ({@code
   * cut}), of {@code tops}, its stage still holding {@code left} of them: in place are the items it
   * said, and the one it said it was about to take a name for once its stage no longer holds it, as
   * an item is renamed out of it whole, in the order begun, each under the name it has now; an item
   * none said a name for is never named or counted in place. When its process outlived its end
   * ({@code held}), the stage's count is {@link #UNKNOWN}, or the stage lost more items than it
   * said (a process that outlived its end unheld and went on renaming), only those it said are
   * known, and the rest may be in place: {@link FilesRefusal#UNSURE}. One that put nothing in place
   * is refused, nothing added; one that put every item in place was cut before its disk saved them;
   * one whose next item found every name taken says so.
   */
  static Drop.Refused partly(Cut cut, List<String> tops, String folder, boolean held, int left) {
    var count = tops.size();
    if (held || left == UNKNOWN) {
      return unsure(cut.said(), count, folder, held);
    }
    var names = new ArrayList<>(cut.said());
    if (count - left > names.size() && cut.taking() != null) {
      names.add(cut.taking());
    }
    if (count - left > names.size()) {
      return unsure(names, count, folder, false);
    }
    var landed = names.size();
    var why = cut.crowded() && landed < count ? ", as " + crowded(tops.get(landed)) : "";
    if (landed == 0) {
      return new Drop.Refused(
          FilesRefusal.FAILED,
          "The drop could not be put in place%s; nothing was added.".formatted(why));
    }
    if (landed == count) {
      return new Drop.Refused(
          FilesRefusal.UNFLUSHED,
          "The drop is in place (%s), but its landing was cut before the workspace's disk saved it."
              .formatted(named(names)),
          names);
    }
    return new Drop.Refused(
        FilesRefusal.PARTLY,
        "Only part of the drop was put in place, %d of %d: %s; the rest was not added%s."
            .formatted(landed, count, named(names), why),
        names);
  }

  /**
   * The answer to a landing into {@code folder} whose items in place are not all known, {@code
   * said} of {@code count} known: still running ({@code held}), or its stage not counted or holding
   * fewer than it said. Nothing of it is offered to be sent again, as any of the rest may be in
   * place, so the person is told to look before dropping it again.
   */
  private static Drop.Refused unsure(List<String> said, int count, String folder, boolean held) {
    var yet = held ? " yet" : "";
    var maybe =
        held ? "may still be put in place, as its landing has not ended" : "may be in place";
    var known =
        said.isEmpty()
            ? "None of the drop is known to be in place%s; some of it %s.".formatted(yet, maybe)
            : "Part of the drop is in place, at least %d of %d: %s; the rest %s."
                .formatted(said.size(), count, named(said), maybe);
    return new Drop.Refused(
        FilesRefusal.UNSURE,
        known + " Look in " + FileNames.shown(folder) + " before dropping any of it again.",
        said);
  }

  /** Why {@code name} did not land: it and every name beside it it may take are taken. */
  private static String crowded(String name) {
    return String.format(
        Locale.ROOT,
        "%s and the %,d names beside it are all taken",
        FileNames.shown(name),
        FileScripts.KEEP_BOTH - 1);
  }

  /**
   * The answer to a landing whose items are all in place, {@code names}, but whose disk did not say
   * it saved them within {@code flush}: not landed, and not refused as nothing added.
   */
  static Drop.Refused unflushed(List<String> names, Duration flush) {
    return new Drop.Refused(
        FilesRefusal.UNFLUSHED,
        "The drop is in place (%s), but the workspace's disk did not finish saving it within %d s."
            .formatted(named(names), flush.toSeconds()),
        names);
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
