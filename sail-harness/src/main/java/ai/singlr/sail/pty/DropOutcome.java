/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Pure refusal verdicts for a drop's landing: turns what {@link DropLanding} read of a cut or
 * unsaved landing into the {@link Drop.Refused} sentence and in-place list answered to the client.
 */
final class DropOutcome {

  /** A count of what a stage still holds that the workspace did not say. */
  static final int UNKNOWN = -1;

  /** At most how many names a sentence names, the rest counted. */
  static final int NAMED = 5;

  /** At most how many chars of names a sentence holds, the rest counted. */
  static final int NAMED_CHARS = 400;

  private DropOutcome() {}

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
  static Drop.Refused partly(
      DropLanding.Cut cut, List<String> tops, String folder, boolean held, int left) {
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
   * The answer to a landing whose items are all in place, {@code names}, but not all known saved:
   * not landed, and not refused as nothing added. It names the paths its run could not sync, {@code
   * unsaved}; when its run named none, its disk did not say it saved them within {@code flush}.
   */
  static Drop.Refused unflushed(List<String> names, List<String> unsaved, Duration flush) {
    var why =
        unsaved.isEmpty()
            ? "the workspace's disk did not finish saving it within %d s"
                .formatted(flush.toSeconds())
            : "%s could not be saved to the workspace's disk".formatted(named(unsaved));
    return new Drop.Refused(
        FilesRefusal.UNFLUSHED,
        "The drop is in place (%s), but %s.".formatted(named(names), why),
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
}
