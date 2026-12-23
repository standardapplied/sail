/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class MessageRefsTest {

  private Sqlite db;
  private StreamLog streamLog;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages messages;
  private String adaId;
  private String channelId;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    streamLog = new StreamLog(db, StreamLog.Listener.NONE);
    fdes = new FdeStore(db);
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
    messages = new ThreadMessages(db, streamLog);
    adaId = fdes.add("ada", "Ada", "ada@example.com", "admin").id();
    channelId = channels.createChannel(adaId, "ch-refs", "eng").value().id();
  }

  @AfterEach
  void tearDown() {
    if (db != null) {
      db.close();
    }
  }

  @Test
  void cleanValidatesDeduplicatesAndRoundTripsRefs() {
    assertEquals(List.of(), MessageRefs.clean(null));
    assertEquals(List.of(), MessageRefs.clean(List.of()));
    assertNull(MessageRefs.encode(List.of()));
    assertEquals(List.of(), MessageRefs.decode(null));
    assertEquals(List.of(), MessageRefs.decode("  "));

    var refs =
        MessageRefs.clean(
            List.of(
                new MessageRefs.Ref(MessageRefs.Kind.FILE, "src/App.java", "  App.java  "),
                new MessageRefs.Ref(MessageRefs.Kind.FILE, "src/App.java", "Duplicate"),
                new MessageRefs.Ref(MessageRefs.Kind.ARTIFACT, "art_123", "   "),
                new MessageRefs.Ref(MessageRefs.Kind.SKILL, "code-review", "Code Review")));
    assertEquals(3, refs.size());
    assertEquals("App.java", refs.get(0).label());
    assertNull(refs.get(1).label());
    assertEquals("Code Review", refs.get(2).label());

    var encoded = MessageRefs.encode(refs);
    assertEquals(refs, MessageRefs.decode(encoded));
    assertEquals(3, MessageRefs.toWire(refs).size());
  }

  @Test
  void cleanRejectsOversizedListsTraversalControlCharsAndInternalMetadata() {
    var tooMany = new ArrayList<MessageRefs.Ref>();
    for (var i = 0; i <= MessageRefs.MAX_REFS; i++) {
      tooMany.add(new MessageRefs.Ref(MessageRefs.Kind.SKILL, "skill-" + i));
    }
    assertThrows(IllegalArgumentException.class, () -> MessageRefs.clean(tooMany));

    for (var badPath :
        List.of(
            "",
            "   ",
            "/etc/passwd",
            "../secret.txt",
            "src/../secret.txt",
            "src/./App.java",
            "src//App.java",
            "src\\App.java",
            ".git/config",
            "sub/.GIT/HEAD",
            ".sail/token",
            ".sail-thread/state",
            "src/a\u0000b.txt",
            "src/a\nb.txt",
            "a".repeat(MessageRefs.MAX_ID_CHARS + 1))) {
      assertThrows(
          IllegalArgumentException.class,
          () -> MessageRefs.clean(List.of(new MessageRefs.Ref(MessageRefs.Kind.FILE, badPath))),
          "Expected rejection for path: " + badPath);
    }

    assertThrows(
        IllegalArgumentException.class,
        () ->
            MessageRefs.clean(
                List.of(new MessageRefs.Ref(MessageRefs.Kind.ARTIFACT, "bad id with spaces"))));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            MessageRefs.clean(
                List.of(
                    new MessageRefs.Ref(
                        MessageRefs.Kind.SKILL, "a".repeat(MessageRefs.MAX_SHORT_ID_CHARS + 1)))));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            MessageRefs.clean(
                List.of(
                    new MessageRefs.Ref(
                        MessageRefs.Kind.SKILL,
                        "ok",
                        "x".repeat(MessageRefs.MAX_LABEL_CHARS + 1)))));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            MessageRefs.clean(
                List.of(new MessageRefs.Ref(MessageRefs.Kind.SKILL, "ok", "bad\nlabel"))));
  }

  @Test
  void threadCreationAndPostMessageEnforceClientIdIdempotencyOnRefs() {
    var refsA = List.of(new MessageRefs.Ref(MessageRefs.Kind.FILE, "src/Main.java", "Main.java"));
    var refsB = List.of(new MessageRefs.Ref(MessageRefs.Kind.FILE, "src/Other.java", "Other.java"));

    var t1 =
        ThreadCreation.createThread(
            threads,
            adaId,
            channelId,
            "c-th-refs",
            "Check Main",
            "Look at Main",
            ThreadStore.Visibility.CHANNEL,
            List.of(),
            "none",
            false,
            refsA);
    assertTrue(t1.created());

    // Exact retry with same refs succeeds idempotently.
    var retry =
        ThreadCreation.createThread(
            threads,
            adaId,
            channelId,
            "c-th-refs",
            "Check Main",
            "Look at Main",
            ThreadStore.Visibility.CHANNEL,
            List.of(),
            "none",
            false,
            refsA);
    assertEquals(t1.value().id(), retry.value().id());
    assertTrue(!retry.created());

    // Retry with different refs is refused with 409 Conflict.
    assertThrows(
        MessagingConflictException.class,
        () ->
            ThreadCreation.createThread(
                threads,
                adaId,
                channelId,
                "c-th-refs",
                "Check Main",
                "Look at Main",
                ThreadStore.Visibility.CHANNEL,
                List.of(),
                "none",
                false,
                refsB));

    var page = messages.messages(adaId, t1.value().id(), null, 10).value().messages();
    assertEquals(refsA, page.getFirst().refs());

    // Post message idempotency with refs.
    var m1 =
        messages.postMessage(
            adaId,
            t1.value().id(),
            "c-msg-refs",
            "Check Other",
            ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
            List.of(),
            refsB);
    assertTrue(m1.created());
    assertEquals(refsB, m1.value().refs());

    var mRetry =
        messages.postMessage(
            adaId,
            t1.value().id(),
            "c-msg-refs",
            "Check Other",
            ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
            List.of(),
            refsB);
    assertEquals(m1.value().id(), mRetry.value().id());
    assertTrue(!mRetry.created());

    assertThrows(
        MessagingConflictException.class,
        () ->
            messages.postMessage(
                adaId,
                t1.value().id(),
                "c-msg-refs",
                "Check Other",
                ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
                List.of(),
                refsA));
  }
}
