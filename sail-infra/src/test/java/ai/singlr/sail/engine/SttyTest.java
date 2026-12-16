/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;

import org.junit.jupiter.api.Test;

class SttyTest {

  @Test
  void aTestRunnersStdoutIsAPipeNotATerminal() {
    assertFalse(Stty.printsToTerminal(), "surefire reads this JVM's stdout through a pipe");
  }

  @Test
  void parseSizeRejectsZeroOrNonPositiveDimensionsAndFallsBack() {
    var fallback = new int[] {24, 80};
    assertArrayEquals(new int[] {40, 120}, Stty.parseSize("40 120\n", fallback));
    assertArrayEquals(new int[] {1, 1}, Stty.parseSize("1 1", fallback));
    assertArrayEquals(fallback, Stty.parseSize("0 0\n", fallback));
    assertArrayEquals(fallback, Stty.parseSize("0 80", fallback));
    assertArrayEquals(fallback, Stty.parseSize("24 0", fallback));
    assertArrayEquals(fallback, Stty.parseSize("-1 80", fallback));
    assertArrayEquals(fallback, Stty.parseSize("24 -5", fallback));
    assertArrayEquals(fallback, Stty.parseSize("", fallback));
    assertArrayEquals(fallback, Stty.parseSize("not numbers", fallback));
    assertArrayEquals(fallback, Stty.parseSize(null, fallback));
  }
}
