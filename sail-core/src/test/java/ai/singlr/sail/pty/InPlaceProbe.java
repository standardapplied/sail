/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.IOException;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * A JVM that takes the locks {@code args[0]} and {@code args[1]} and becomes a shell in place,
 * keeping the first one's descriptor alone: the shell says whether each descriptor is still open,
 * then what its environment and its process id are, and waits for its standard input to end.
 */
final class InPlaceProbe {

  private InPlaceProbe() {}

  public static void main(String[] args) throws IOException {
    var kept = InPlace.claim(Path.of(args[0])).orElseThrow();
    var dropped = InPlace.claim(Path.of(args[1])).orElseThrow();
    var script =
        "[ -e /dev/fd/"
            + kept
            + " ] && echo kept; [ -e /dev/fd/"
            + dropped
            + " ] || echo dropped; echo \"$HANDED_TO $$\"; read line; exit 0";
    var refused =
        InPlace.become(
            List.of("/bin/sh", "-c", script), Map.of("HANDED_TO", "the-shell"), Set.of(kept));
    System.out.println("REFUSED " + refused.getMessage());
    System.exit(1);
  }
}
