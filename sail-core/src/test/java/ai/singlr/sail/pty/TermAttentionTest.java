/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.util.Base64;
import org.junit.jupiter.api.Test;

class TermAttentionTest {

  private static TermAttention.Update feed(
      TermAttention tracker, String text, boolean shown, long nowMillis) {
    var bytes = text.getBytes(StandardCharsets.UTF_8);
    return tracker.feed(bytes, bytes.length, shown, nowMillis);
  }

  private static String b64(String text) {
    return Base64.getEncoder().encodeToString(text.getBytes(StandardCharsets.UTF_8));
  }

  @Test
  void bareBellRaisesBellOnceAndRepeatedBellsDoNotChurn() {
    var tracker = new TermAttention();

    // BEL terminating OSC 0 window title must NOT ring the bell.
    var title = feed(tracker, "\u001b]0;Window Title\u0007", false, 100L);
    assertFalse(title.changed());
    assertEquals(PtyMessage.Attention.NONE, tracker.current());

    // BEL inside DCS / APC / PM / SOS strings must NOT ring the bell.
    var dcs = feed(tracker, "\u001bPpayload\u0007still\u001b\\", false, 101L);
    assertFalse(dcs.changed());
    assertEquals(PtyMessage.Attention.NONE, tracker.current());

    // Bare BEL in ground state rings the bell.
    var bell = feed(tracker, "hi\u0007", false, 200L);
    assertTrue(bell.changed());
    assertNull(bell.statusQueryReply());
    assertEquals(new PtyMessage.Attention("bell", "", "", "", 200L), tracker.current());

    // Repeated bare BELs while already alerting are a no-op (prevents disk/SSE storms).
    var bell2 = feed(tracker, "\u0007\u0007\u0007", false, 300L);
    assertFalse(bell2.changed());
    assertEquals(new PtyMessage.Attention("bell", "", "", "", 200L), tracker.current());
  }

  @Test
  void osc9RaisesNotificationAndIgnoresConEmuProgressCwdAndBlankPayloads() {
    var tracker = new TermAttention();

    // ConEmu / Ghostty / Antigravity progress (9;4) and CWD (9;9) sequences must be ignored.
    assertFalse(feed(tracker, "\u001b]9;4;4;100\u0007", false, 100L).changed());
    assertFalse(feed(tracker, "\u001b]9;4\u0007", false, 101L).changed());
    assertFalse(feed(tracker, "\u001b]9;9;/home/dev/workspace\u0007", false, 102L).changed());
    assertFalse(feed(tracker, "\u001b]9;9\u0007", false, 103L).changed());
    assertFalse(feed(tracker, "\u001b]9;   \u0007", false, 104L).changed());
    assertEquals(PtyMessage.Attention.NONE, tracker.current());

    // Valid OSC 9 (including body starting with "4 " without semicolon) raises notification.
    var notif = feed(tracker, "\u001b]9;4 tests passed\u0007", false, 200L);
    assertTrue(notif.changed());
    assertEquals(
        new PtyMessage.Attention("notification", "", "", "4 tests passed", 200L),
        tracker.current());

    // Identical repeated OSC 9 does not churn; different OSC 9 replaces.
    assertFalse(feed(tracker, "\u001b]9;4 tests passed\u0007", false, 250L).changed());
    assertTrue(feed(tracker, "\u001b]9;5 tests passed\u0007", false, 260L).changed());
    assertEquals(
        new PtyMessage.Attention("notification", "", "", "5 tests passed", 260L),
        tracker.current());

    // Weaker bell cannot replace stronger notification.
    assertFalse(feed(tracker, "\u0007", false, 300L).changed());
    assertEquals(
        new PtyMessage.Attention("notification", "", "", "5 tests passed", 260L),
        tracker.current());
  }

  @Test
  void osc777NotifyParsesTitleAndBodyAndIgnoresOtherSubcommands() {
    var tracker = new TermAttention();

    assertFalse(feed(tracker, "\u001b]777;other;foo;bar\u001b\\", false, 100L).changed());
    assertFalse(feed(tracker, "\u001b]777;notify; ; \u0007", false, 101L).changed());
    assertEquals(PtyMessage.Attention.NONE, tracker.current());

    var both = feed(tracker, "\u001b]777;notify;Codex;Approval;requested\u001b\\", false, 200L);
    assertTrue(both.changed());
    assertEquals(
        new PtyMessage.Attention("notification", "", "Codex", "Approval;requested", 200L),
        tracker.current());

    // Title-only OSC 777 replaces prior notification (different content, equal rank).
    var titleOnly = feed(tracker, "\u001b]777;notify;Done\u0007", false, 300L);
    assertTrue(titleOnly.changed());
    assertEquals(new PtyMessage.Attention("notification", "", "Done", "", 300L), tracker.current());
  }

  @Test
  void osc7501HandlesAllStatesRealCliPayloadsDualSlotPrecedenceAndReset() {
    var tracker = new TermAttention();

    // Ring bell first (slot 2).
    assertTrue(feed(tracker, "\u0007", false, 100L).changed());
    assertEquals("bell", tracker.current().kind());

    // Real Claude Code OSC 7501 permission payload (slot 1 beats bell).
    var claude =
        "\u001b]7501;state=blocked:app=claude-code:kind=permission:msg="
            + "dHJ1c3QgdGhpcyBmb2xkZXI=\u0007";
    assertTrue(feed(tracker, claude, false, 200L).changed());
    assertEquals(
        new PtyMessage.Attention("blocked", "permission", "", "trust this folder", 200L),
        tracker.current());

    // Repeating identical status does not churn.
    assertFalse(feed(tracker, claude, false, 250L).changed());
    assertEquals(200L, tracker.current().atMillis());

    // Malformed id (whitespace, control/format chars, or >64 chars) is rejected, never aliased.
    assertFalse(feed(tracker, "\u001b]7501;state=clear:id=   \u0007", false, 260L).changed());
    assertFalse(feed(tracker, "\u001b]7501;state=done:id=a\u200Bb\u0007", false, 260L).changed());
    assertFalse(
        feed(tracker, "\u001b]7501;state=clear:id=" + "x".repeat(65) + "\u0007", false, 261L)
            .changed());
    assertEquals("blocked", tracker.current().kind());

    // Same root record: newest status replaces prior ("done" replaces "blocked").
    var done =
        "\u001b]7501;state=done:title=" + b64("Build") + ":msg=b2s\u0007"; // "b2s" = unpadded "ok"
    assertTrue(feed(tracker, done, false, 300L).changed());
    assertEquals(new PtyMessage.Attention("done", "", "Build", "ok", 300L), tracker.current());

    // state=idle takes back only blocked, preserving done/error; state=working clears root record
    // without clearing slot 2's bell!
    assertFalse(feed(tracker, "\u001b]7501;state=idle\u0007", false, 350L).changed());
    assertEquals("done", tracker.current().kind(), "idle must not clear done");
    assertTrue(feed(tracker, "\u001b]7501;state=working\u0007", false, 400L).changed());
    assertEquals(new PtyMessage.Attention("bell", "", "", "", 100L), tracker.current());
    assertTrue(
        feed(tracker, "\u001b]7501;state=blocked:kind=permission\u0007", false, 410L).changed());
    assertTrue(
        feed(tracker, "\u001b]7501;state=idle\u0007", false, 420L).changed(),
        "idle takes back blocked");
    assertEquals("bell", tracker.current().kind());

    // Real Codex payload with non-empty id and ST terminator.
    var codex = "\u001b]7501;state=blocked:app=codex:kind=question:id=startup/update\u001b\\";
    assertTrue(feed(tracker, codex, false, 500L).changed());
    assertEquals(new PtyMessage.Attention("blocked", "question", "", "", 500L), tracker.current());

    // Real Antigravity auth payload (Base64 containing '/').
    var agy =
        "\u001b]7501;state=blocked:kind=auth:app=antigravity:msg=VHJ1c3QgdGhpcyBmb2xkZXI/\u0007";
    assertTrue(feed(tracker, agy, false, 600L).changed());
    assertEquals(
        new PtyMessage.Attention("blocked", "auth", "", "Trust this folder?", 600L),
        tracker.current());

    // OSC 133;A drops blocked records (leaving slot 2 bell).
    assertTrue(feed(tracker, "\u001b]133;A\u0007", false, 700L).changed());
    assertEquals(new PtyMessage.Attention("bell", "", "", "", 100L), tracker.current());

    // Error survives OSC 133;A and ESC c; blocked does not.
    assertTrue(
        feed(
                tracker,
                "\u001b]7501;state=error:kind=permission:msg=not-base64!!!\u0007",
                false,
                800L)
            .changed());
    assertEquals(
        new PtyMessage.Attention("error", "", "", "", 800L),
        tracker.current(),
        "kind is ignored for non-blocked and invalid base64 degrades to empty");
    assertTrue(feed(tracker, "\u001b]7501;state=blocked:id=sub\u0007", false, 900L).changed());
    assertEquals("blocked", tracker.current().kind());
    assertTrue(feed(tracker, "\u001bc", false, 950L).changed(), "ESC c drops blocked");
    assertEquals(
        new PtyMessage.Attention("error", "", "", "", 800L),
        tracker.current(),
        "error record survives ESC c");

    // Scoped clear removes only its id; bare state=clear removes all status records (not slot 2!).
    assertFalse(feed(tracker, "\u001b]7501;state=done:id=job-1\u0007", false, 960L).changed());
    assertFalse(feed(tracker, "\u001b]7501;state=clear:id=job-1\u0007", false, 970L).changed());
    assertTrue(feed(tracker, "\u001b]7501;state=working\u0007", false, 980L).changed());
    assertEquals(
        "bell", tracker.current().kind(), "scoped clear removed job-1 before root cleared");
    assertTrue(feed(tracker, "\u001b]7501;state=error:id=job-2\u0007", false, 990L).changed());
    assertEquals("error", tracker.current().kind());
    assertTrue(feed(tracker, "\u001b]7501;state=clear\u0007", false, 1000L).changed());
    assertEquals("bell", tracker.current().kind());
  }

  @Test
  void osc7501QueryReturnsMatchingTerminatorReplyEvenWhenShown() {
    var tracker = new TermAttention();

    var belQuery = feed(tracker, "\u001b]7501;?\u0007", true, 100L);
    assertFalse(belQuery.changed());
    assertNotNull(belQuery.statusQueryReply());
    assertArrayEquals(
        "\u001b]7501;?\u0007".getBytes(StandardCharsets.US_ASCII), belQuery.statusQueryReply());
    assertEquals(PtyMessage.Attention.NONE, tracker.current());

    var stQuery = feed(tracker, "\u001b]7501;?\u001b\\", false, 200L);
    assertFalse(stQuery.changed());
    assertNotNull(stQuery.statusQueryReply());
    assertArrayEquals(
        "\u001b]7501;?\u001b\\".getBytes(StandardCharsets.US_ASCII), stQuery.statusQueryReply());
  }

  @Test
  void chunkSplittingOverflowCapAbortControlsAndPriorityBoundedEvictionWorkCleanly() {
    var tracker = new TermAttention();

    // Feed OSC 7501 one byte at a time across chunk boundaries.
    var seq =
        ("\u001b]7501;state=blocked:kind=question:msg=" + b64("Proceed?") + "\u001b\\")
            .getBytes(StandardCharsets.UTF_8);
    var changedCount = 0;
    for (var b : seq) {
      if (tracker.feed(new byte[] {b}, 1, false, 100L).changed()) {
        changedCount++;
      }
    }
    assertEquals(1, changedCount);
    assertEquals(
        new PtyMessage.Attention("blocked", "question", "", "Proceed?", 100L), tracker.current());
    assertTrue(tracker.clear());
    assertFalse(tracker.clear(), "clearing empty tracker is a no-op");

    // Oversized OSC (>4096 bytes) is discarded AND its terminating BEL does not ring bell.
    var hugeOsc = "\u001b]52;c;" + "A".repeat(TermAttention.MAX_OSC_BYTES + 2000) + "\u0007";
    assertFalse(feed(tracker, hugeOsc, false, 200L).changed());
    assertEquals(PtyMessage.Attention.NONE, tracker.current());

    // CAN (0x18) aborts an in-flight OSC cleanly so following text is parsed normally.
    assertFalse(feed(tracker, "\u001b]9;aborted\u0018normal", false, 300L).changed());
    assertTrue(feed(tracker, "\u0007", false, 301L).changed());
    assertEquals("bell", tracker.current().kind());
    assertTrue(tracker.clear());

    // Bounded status records (>16 distinct ids) evict oldest lowest-rank first, never dropping an
    // active blocked root record behind lower-ranked done sub-records!
    assertTrue(
        feed(tracker, "\u001b]7501;state=blocked:kind=permission\u0007", false, 900L).changed());
    for (var i = 0; i < 24; i++) {
      feed(tracker, "\u001b]7501;state=done:id=job-" + i + "\u0007", false, 1000L + i);
    }
    assertEquals(
        new PtyMessage.Attention("blocked", "permission", "", "", 900L),
        tracker.current(),
        "active blocked root record must not be evicted by done sub-records");

    // When all 16 slots are blocked, an incoming lower-ranked done does not evict any blocked slot.
    tracker.clear();
    for (var i = 0; i < AttentionState.MAX_STATUS_RECORDS; i++) {
      feed(tracker, "\u001b]7501;state=blocked:id=b-" + i + "\u0007", false, 2000L + i);
    }
    assertFalse(feed(tracker, "\u001b]7501;state=done:id=low\u0007", false, 2100L).changed());
    for (var i = 0; i < AttentionState.MAX_STATUS_RECORDS; i++) {
      feed(tracker, "\u001b]7501;state=working:id=b-" + i + "\u0007", false, 2200L + i);
    }
    assertEquals(
        PtyMessage.Attention.NONE,
        tracker.current(),
        "lower-ranked done was not inserted when all 16 slots held blocked");

    // Gather-thread sidecar persist cooldown throttles rapid same-kind transitions.
    var n1 = new PtyMessage.Attention("notification", "", "", "a", 1L);
    var n2 = new PtyMessage.Attention("notification", "", "", "b", 2L);
    var blk = new PtyMessage.Attention("blocked", "question", "", "c", 3L);
    assertTrue(tracker.shouldPersist(PtyMessage.Attention.NONE, n1, 100L, 1_000L));
    assertFalse(tracker.shouldPersist(n1, n2, 500L, 1_000L));
    assertTrue(tracker.shouldPersist(n1, n2, 1_200L, 1_000L));
    assertTrue(tracker.shouldPersist(n2, blk, 1_300L, 1_000L), "kind change persists immediately");
  }

  @Test
  void suppressesWhileShownSeedsSanitizedFromMetaAndSanitizesUntrustedText() {
    var tracker = new TermAttention();
    assertFalse(
        feed(tracker, "\u0007\u001b]9;hi\u0007\u001b]7501;state=blocked\u0007", true, 100L)
            .changed());
    assertEquals(PtyMessage.Attention.NONE, tracker.current());

    // Seeded from SessionMeta on resume (re-sanitized and validated).
    var persisted =
        new PtyMessage.Attention("blocked", "permission", "", "trust\u202Ethis\nfolder", 555L);
    var resumed = new TermAttention(persisted);
    assertEquals(
        new PtyMessage.Attention("blocked", "permission", "", "trustthis folder", 555L),
        resumed.current());
    assertTrue(feed(resumed, "\u001b]7501;state=working\u0007", false, 600L).changed());
    assertEquals(PtyMessage.Attention.NONE, resumed.current());

    // Invalid persisted kind degrades safely to NONE.
    assertEquals(
        PtyMessage.Attention.NONE,
        new TermAttention(new PtyMessage.Attention("bogus", "", "", "", 1L)).current());

    // Sanitizer strips controls, bidi overrides (U+202E, U+2066), zero-width (U+200B, U+FEFF),
    // collapses newlines/tabs/non-breaking spaces, and clips without splitting surrogate pairs.
    var dirty = "  line1\r\n\t\u00A0line2\u202Eevil\u2066\u200B\uFEFF\u0000ok  ";
    assertEquals("line1 line2evilok", AttentionText.sanitize(dirty, 100));

    var emoji = "\uD83D\uDE80".repeat(5); // 5 rockets = 10 UTF-16 code units
    assertEquals("\uD83D\uDE80\uD83D\uDE80", AttentionText.sanitize(emoji, 5));
    assertEquals("", AttentionText.sanitize("", 10));
    assertEquals("", AttentionText.sanitize(null, 10));
  }
}
