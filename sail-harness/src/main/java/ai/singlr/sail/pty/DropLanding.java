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
 * One landing's run in the workspace ({@link FileScripts#DROP_LAND}), under the workspace's write
 * lock, ended once it said nothing for its bound, as a save's run is after its go: each name it
 * says starts its quiet anew, so a landing of many items is never cut while it moves, and one hung
 * on a frozen disk (a rename, the sync) lets go of the lock it runs under.
 */
final class DropLanding {

  /**
   * How long a landing may say nothing ({@code within}) on {@code clock}, looked at by {@code
   * later}.
   */
  record Bound(DropSlots.Later later, LongSupplier clock, Duration within) {}

  /**
   * A landing's names, each as its top landed under, and whether its run synced the folder's disk
   * and removed the stage: not when it was ended after its last name, the items in place.
   */
  record Landed(List<String> names, boolean synced) {}

  private final FileScripts.Script landing;
  private final Bound bound;
  private long said;
  private boolean done;

  private DropLanding(FileScripts.Script landing, Bound bound) {
    this.landing = landing;
    this.bound = bound;
    this.said = bound.clock().getAsLong();
  }

  /**
   * Runs the landing of {@code fields} in {@code container}, held to {@code bound}: landed once it
   * said {@code count} names, synced only when it ended well; null when it said fewer.
   */
  static Landed run(
      FileScripts files, String container, List<String> fields, int count, Bound bound)
      throws IOException {
    try (var script = files.start(container, FileScripts.DROP_LAND, fields, false)) {
      var watch = new DropLanding(script, bound);
      watch.look(bound.within());
      try {
        var names = new ArrayList<String>();
        for (var name = script.field(); name != null; name = script.field()) {
          names.add(name);
          watch.said();
        }
        var status = script.status();
        return names.size() == count ? new Landed(List.copyOf(names), status == 0) : null;
      } finally {
        watch.done();
      }
    }
  }

  /** The run said a name now. */
  private synchronized void said() {
    said = bound.clock().getAsLong();
  }

  /** The run ended: it is watched no more. */
  private synchronized void done() {
    done = true;
  }

  private void look(Duration after) {
    bound
        .later()
        .after(
            after,
            () -> {
              var left = left();
              if (left > 0) {
                look(Duration.ofNanos(left));
              } else if (left == 0) {
                landing.end();
              }
            });
  }

  /**
   * How long it may still say nothing: zero once it said nothing for its bound; below once done.
   */
  private synchronized long left() {
    return done ? -1 : Math.max(0, bound.within().toNanos() - (bound.clock().getAsLong() - said));
  }
}
