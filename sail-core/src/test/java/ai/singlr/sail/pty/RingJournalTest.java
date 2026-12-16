/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class RingJournalTest {

  @TempDir Path dir;

  private static byte[] bytes(String s) {
    return s.getBytes(StandardCharsets.UTF_8);
  }

  @Test
  void aRetainedSafeStartReplaysHistoryNotNothing() throws Exception {
    try (var ring = RingJournal.open(dir.resolve("s.ring"), 1024)) {
      ring.append(bytes("first\n"), 6);
      ring.markSafe();
      ring.append(bytes("second"), 6);
      ring.markSafe();

      var tail = ring.tail(1024);

      assertTrue(tail.safe());
      assertEquals(0, tail.startOffset(), "the oldest in-budget safe start wins — history replays");
      assertArrayEquals(bytes("first\nsecond"), tail.bytes());
    }
  }

  @Test
  void aNarrowerWindowStartsAtTheOldestSafeBoundaryInsideIt() throws Exception {
    // capacity 1024 → checkpoints at least 16 bytes apart; each line below is 20 bytes.
    try (var ring = RingJournal.open(dir.resolve("s.ring"), 1024)) {
      for (var i = 0; i < 4; i++) {
        ring.append(bytes("line-" + i + "-aaaaaaaaaaaa\n"), 20);
        ring.markSafe();
      }

      var whole = ring.tail(1024);
      assertTrue(whole.safe());
      assertEquals(0, whole.startOffset(), "the stream start is a safe start");

      var narrow = ring.tail(50); // the window begins at 30, inside line 1
      assertTrue(narrow.safe());
      assertEquals(40, narrow.startOffset(), "starts at the first boundary inside the window");
      assertArrayEquals(bytes("line-2-aaaaaaaaaaaa\nline-3-aaaaaaaaaaaa\n"), narrow.bytes());

      ring.append(bytes("x".repeat(30)), 30); // a partial line, no boundary yet
      var tiny = ring.tail(10); // no boundary inside: from the window start, flagged unsafe
      assertFalse(tiny.safe());
      assertEquals(100, tiny.startOffset());
    }
  }

  @Test
  void safeStartsThatLeaveTheRingAreForgottenAndTheNextOneInsideWins() throws Exception {
    try (var ring = RingJournal.open(dir.resolve("s.ring"), 100)) {
      for (var i = 0; i < 12; i++) {
        ring.append(bytes(String.format("%09d\n", i)), 10);
        ring.markSafe();
      }
      // 120 bytes written into a 100-byte ring: offsets below 20 are gone.
      var tail = ring.tail(100);
      assertTrue(tail.safe());
      assertEquals(20, tail.startOffset(), "the oldest boundary still in the ring");
      assertEquals(100, tail.bytes().length);
      assertEquals("000000002\n", new String(tail.bytes(), 0, 10, StandardCharsets.UTF_8));
    }
  }

  @Test
  void historySurvivesReopen() throws Exception {
    var path = dir.resolve("s.ring");
    try (var ring = RingJournal.open(path, 64)) {
      ring.append(bytes("persisted\n"), 10);
      ring.markSafe();
    }
    try (var ring = RingJournal.open(path, 64)) {
      assertEquals(10, ring.totalWritten());
      ring.append(bytes("more"), 4);
      var tail = ring.tail(64);
      assertTrue(tail.safe());
      assertEquals(0, tail.startOffset(), "the persisted safe start survives reopen");
      assertArrayEquals(bytes("persisted\nmore"), tail.bytes());
    }
  }

  @Test
  void wrappingKeepsTheNewestBytesInOrder() throws Exception {
    try (var ring = RingJournal.open(dir.resolve("s.ring"), 16)) {
      ring.append(bytes("0123456789"), 10);
      ring.append(bytes("abcdefghij"), 10);

      var tail = ring.tail(16);

      assertFalse(tail.safe(), "the watermark fell out of the window");
      assertEquals(4, tail.startOffset());
      assertArrayEquals(bytes("456789abcdefghij"), tail.bytes());
    }
  }

  @Test
  void aSafeStartThatWouldDiscardMostOfTheWindowYieldsToAnUnsafeReplayOfIt() throws Exception {
    try (var ring = RingJournal.open(dir.resolve("s.ring"), 1024)) {
      ring.append(bytes("x".repeat(300) + "\n"), 301);
      ring.markSafe();

      var tail = ring.tail(100); // the window begins at 201; the only boundary inside is the end
      assertFalse(tail.safe(), "an empty safe replay is no replay");
      assertEquals(201, tail.startOffset());
      assertEquals(100, tail.bytes().length, "the window is replayed, unsafe, not nothing");

      ring.append(bytes("y".repeat(40) + "\n"), 41);
      ring.markSafe();
      var costly = ring.tail(100); // the window begins at 242; the boundary at 301 costs 59 of 100
      assertFalse(costly.safe(), "more than half the window is still too much to discard");
      var affordable = ring.tail(82); // the window begins at 260; the same boundary costs 41 of 82
      assertTrue(affordable.safe(), "half the window buys a safe start");
      assertEquals(301, affordable.startOffset());
      assertArrayEquals(bytes("y".repeat(40) + "\n"), affordable.bytes());
      var whole = ring.tail(342); // the whole stream: its start is free
      assertTrue(whole.safe());
      assertEquals(0, whole.startOffset());
    }
  }

  @Test
  void aRingWithNothingAppendedYetReopensAsEmptyHistory() throws Exception {
    var path = dir.resolve("s.ring");
    try (var ring = RingJournal.open(path, 64)) {
      assertEquals(0, ring.totalWritten());
    }
    try (var ring = RingJournal.open(path, 64)) {
      assertEquals(0, ring.totalWritten(), "a child that has not spoken yet has a readable ring");
      assertEquals(0, ring.tail(64).bytes().length);
    }
  }

  @Test
  void aTruncatedRingIsRefusedWithTheReasonNeverReadAsEmpty() throws Exception {
    var path = dir.resolve("s.ring");
    try (var ring = RingJournal.open(path, 64)) {
      ring.append(bytes("twelve bytes"), 12);
    }
    var whole = Files.readAllBytes(path);
    Files.write(path, java.util.Arrays.copyOf(whole, whole.length - 4));

    var refused = assertThrows(IOException.class, () -> RingJournal.open(path, 64));
    assertTrue(refused.getMessage().contains("truncated"), refused.getMessage());

    Files.write(path, java.util.Arrays.copyOf(whole, 20));
    var header = assertThrows(IOException.class, () -> RingJournal.open(path, 64));
    assertTrue(header.getMessage().contains("Not a sail ring journal"), header.getMessage());
  }

  @Test
  void aForeignFileOrMismatchedCapacityRefusesLoudly() throws Exception {
    var path = dir.resolve("s.ring");
    Files.writeString(path, "not a ring journal at all, definitely");
    assertThrows(IOException.class, () -> RingJournal.open(path, 64));

    var good = dir.resolve("good.ring");
    try (var ring = RingJournal.open(good, 64)) {
      ring.append(bytes("x"), 1);
    }
    assertThrows(IOException.class, () -> RingJournal.open(good, 128));
  }

  @Test
  void tailIsBoundedByMaxBytesWhenNoWatermarkApplies() throws Exception {
    try (var ring = RingJournal.open(dir.resolve("s.ring"), 1024)) {
      ring.append(bytes("aaaaabbbbbccccc"), 15);

      var tail = ring.tail(5);

      assertFalse(tail.safe());
      assertEquals(10, tail.startOffset());
      assertArrayEquals(bytes("ccccc"), tail.bytes());
    }
  }

  @Test
  void aFreshRingIsCreatedOwnerOnly() throws Exception {
    var path = dir.resolve("private.ring");
    try (var ring = RingJournal.open(path, 1024)) {
      ring.append(bytes("secret"), 6);
    }
    assertEquals(
        "rw-------",
        java.nio.file.attribute.PosixFilePermissions.toString(Files.getPosixFilePermissions(path)),
        "session bytes are as private as the socket that serves them");
  }

  @Test
  void sinceServesExactDeltasAcrossWrapsAndHandoversAndEmptyWhenOutOfWindow() throws Exception {
    var path = dir.resolve("delta.ring");
    try (var ring = RingJournal.open(path, 16)) {
      assertArrayEquals(new byte[0], ring.since(0).orElseThrow(), "empty ring at offset 0");
      assertTrue(ring.since(1).isEmpty(), "beyond end on empty ring");
      assertTrue(ring.since(-1).isEmpty(), "negative offset");

      ring.append(bytes("0123456789"), 10);
      assertArrayEquals(new byte[0], ring.since(10).orElseThrow(), "caught up");
      assertArrayEquals(bytes("56789"), ring.since(5).orElseThrow(), "mid-ring delta");
      assertArrayEquals(bytes("0123456789"), ring.since(0).orElseThrow(), "from start");
      assertTrue(ring.since(11).isEmpty(), "past totalWritten");

      // Wrap past offset 0: totalWritten = 24, capacity = 16 -> windowStart = 8.
      ring.append(bytes("abcdefghijklmn"), 14);
      assertEquals(24, ring.totalWritten());
      assertTrue(ring.since(7).isEmpty(), "overwritten byte below windowStart");
      assertArrayEquals(
          bytes("89abcdefghijklmn"), ring.since(8).orElseThrow(), "exact windowStart");
      assertArrayEquals(bytes("klmn"), ring.since(20).orElseThrow(), "delta spanning wrap");
    }

    // Reopen across simulated host handover: totalWritten and windowStart survive seamlessly.
    try (var reopened = RingJournal.open(path, 16)) {
      assertEquals(24, reopened.totalWritten());
      assertTrue(reopened.since(7).isEmpty());
      assertArrayEquals(bytes("89abcdefghijklmn"), reopened.since(8).orElseThrow());
      reopened.append(bytes("XYZ"), 3);
      assertEquals(27, reopened.totalWritten());
      assertArrayEquals(bytes("klmnXYZ"), reopened.since(20).orElseThrow());
      assertTrue(reopened.since(10).isEmpty(), "windowStart advanced to 11");
      assertArrayEquals(bytes("bcdefghijklmnXYZ"), reopened.since(11).orElseThrow());
    }
  }
}
