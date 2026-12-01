/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.lang.reflect.Modifier;
import java.nio.channels.Pipe;
import java.nio.channels.ReadableByteChannel;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/**
 * The host's drop slots alone: what a settled drop leaves, whose answers are kept and for how long,
 * and who a forgotten drop lets in.
 */
class DropSlotsTest {

  private static final String CONTAINER = "acme-dock";

  private final List<Pipe> pipes = new ArrayList<>();

  @AfterEach
  void tearDown() throws IOException {
    for (var pipe : pipes) {
      pipe.source().close();
      pipe.sink().close();
    }
  }

  /** A person's last answers are kept and theirs alone: another's settling evicts none of them. */
  @Test
  void settlingADropEvictsNoOtherPersonsAnswerNorADropUnderWay() throws Exception {
    var slots = new DropSlots(Drops.RESUMABLE, new DropBench.Later());
    var landed = new PtyMessage.DropLanded(List.of("a"));
    var hers = slots.admit("ana", CONTAINER, source());
    slots.settle(hers, landed);
    var serving = source();
    var under = slots.admit("ben", CONTAINER, serving);
    for (var i = 0; i < 3; i++) {
      slots.settle(slots.admit("ben", CONTAINER, source()), landed);
    }
    assertEquals(
        new DropTransfer.Claim.Ended(landed), slots.claim(hers.id(), "ana", CONTAINER, source()));
    assertSame(
        serving,
        assertInstanceOf(
                DropTransfer.Claim.Served.class,
                slots.claim(under.id(), "ben", CONTAINER, source()))
            .by());
    assertEquals(1, slots.underWay());
  }

  /** A kept answer is forgotten once the resume's window passed. */
  @Test
  void aKeptAnswerIsForgottenOnceTheWindowPassed() throws Exception {
    var later = new DropBench.Later();
    var slots = new DropSlots(Drops.RESUMABLE, later);
    var landed = new PtyMessage.DropLanded(List.of("a"));
    var transfer = slots.admit("ana", CONTAINER, source());
    slots.settle(transfer, landed);
    assertEquals(
        new DropTransfer.Claim.Ended(landed),
        slots.claim(transfer.id(), "ana", CONTAINER, source()));
    later.runNext(Drops.RESUMABLE);
    assertEquals(
        new DropTransfer.Claim.Ended(
            new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE)),
        slots.claim(transfer.id(), "ana", CONTAINER, source()));
  }

  /**
   * A drop forgotten (cancelled, or refused before it was staged) lets in a resume waiting to take
   * it over, which then finds it not resumable.
   */
  @Test
  void forgettingADropLetsAWaitingResumeIn() throws Exception {
    var slots = new DropSlots(Drops.RESUMABLE, new DropBench.Later());
    var transfer = slots.admit("ana", CONTAINER, source());
    var waiting =
        assertInstanceOf(
            DropTransfer.Claim.Served.class,
            slots.claim(transfer.id(), "ana", CONTAINER, source()));
    assertFalse(waiting.given().isDone());
    slots.forget(transfer);
    assertTrue(waiting.given().isDone(), "the waiting resume is let in");
    assertEquals(
        new DropTransfer.Claim.Ended(
            new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE)),
        slots.claim(transfer.id(), "ana", CONTAINER, source()));
    assertEquals(0, slots.underWay());
  }

  /**
   * One person's 40 settled drops leave two answers and no transfer: none is reachable from the
   * slots or the work they left for later, so ended drops hold no memory but their last answers.
   */
  @Test
  void settledDropsLeaveTheirAnswersAndNoTransfer() throws Exception {
    var later = new DropBench.Later();
    var slots = new DropSlots(Drops.RESUMABLE, later);
    var ids = new ArrayList<String>();
    for (var i = 0; i < 40; i++) {
      var transfer = slots.admit("mallory", CONTAINER, source());
      ids.add(transfer.id());
      slots.settle(transfer, new PtyMessage.DropLanded(List.of("a" + i)));
    }
    assertFalse(Reach.of(slots, later.due).reaches(DropTransfer.class), "no transfer is held");
    assertEquals(0, slots.underWay());
    assertEquals(
        new DropTransfer.Claim.Ended(new PtyMessage.DropLanded(List.of("a39"))),
        slots.claim(ids.get(39), "mallory", CONTAINER, source()));
    assertEquals(
        new DropTransfer.Claim.Ended(new PtyMessage.DropLanded(List.of("a38"))),
        slots.claim(ids.get(38), "mallory", CONTAINER, source()));
    assertEquals(
        FilesRefusal.NOT_RESUMABLE,
        assertInstanceOf(
                PtyMessage.FilesRefused.class,
                assertInstanceOf(
                        DropTransfer.Claim.Ended.class,
                        slots.claim(ids.get(37), "mallory", CONTAINER, source()))
                    .answer())
            .kind());
  }

  /**
   * What is reachable from some roots through this package's objects, their maps, collections and
   * arrays: the structure itself, not the collector's timing.
   */
  static final class Reach {
    private final Set<Object> seen = Collections.newSetFromMap(new IdentityHashMap<>());
    private final List<Object> next = new ArrayList<>();

    static Reach of(Object... roots) {
      var reach = new Reach();
      reach.next.addAll(Arrays.asList(roots));
      return reach;
    }

    boolean reaches(Class<?> kind) throws IllegalAccessException {
      while (!next.isEmpty()) {
        var at = next.removeLast();
        if (at == null || !seen.add(at)) {
          continue;
        }
        if (kind.isInstance(at)) {
          return true;
        }
        switch (at) {
          case Map<?, ?> map -> {
            next.addAll(List.copyOf(map.keySet()));
            next.addAll(new ArrayList<>(map.values()));
          }
          case Collection<?> all -> next.addAll(new ArrayList<>(all));
          case Object[] array -> next.addAll(Arrays.asList(array));
          default -> {
            if (at.getClass().getName().startsWith(DropSlotsTest.class.getPackageName() + ".")) {
              fields(at);
            }
          }
        }
      }
      return false;
    }

    private void fields(Object at) throws IllegalAccessException {
      for (var type = at.getClass();
          type.getName().startsWith(DropSlotsTest.class.getPackageName() + ".");
          type = type.getSuperclass()) {
        for (var field : type.getDeclaredFields()) {
          if (!Modifier.isStatic(field.getModifiers()) && !field.getType().isPrimitive()) {
            field.setAccessible(true);
            next.add(field.get(at));
          }
        }
      }
    }
  }

  /** A channel of a pipe of this test's own, closed when it ends. */
  private ReadableByteChannel source() throws IOException {
    var pipe = Pipe.open();
    pipes.add(pipe);
    return pipe.source();
  }
}
