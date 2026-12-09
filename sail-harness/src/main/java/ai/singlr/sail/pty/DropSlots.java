/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.nio.channels.ReadableByteChannel;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

/**
 * The host's drop transfers against their bounds: admitted while the host has fewer than {@link
 * #UNDER_WAY} under way and their person fewer than {@link #PER_PERSON}, the ones waiting to be
 * resumed among them; found again only by their person in their workspace; a parked one cut once it
 * waited {@code resumable}. Once a transfer ends only its answer is kept, for {@code resumable} and
 * a person's last {@link #PER_PERSON} alone, so what one person's ended drops hold is two answers,
 * never their transfers. Admitting, finding and cutting are each one step under its monitor, so a
 * resume and an expiry never both take one.
 */
final class DropSlots {

  /** The most drops under way on the host, waiting ones among them. */
  static final int UNDER_WAY = 8;

  /** The most drops under way for one person, and the most answers kept for one. */
  static final int PER_PERSON = 2;

  /** Runs work once a span has passed: an expiry, a kept answer's end, an idle watch's look. */
  @FunctionalInterface
  interface Later {
    CompletableFuture<Void> after(Duration after, Runnable then);

    /**
     * On a virtual thread of its own once the span passed, as the work may cut a drop, which runs a
     * workspace's script and waits for it.
     */
    Later REAL =
        (after, then) ->
            CompletableFuture.runAsync(
                then,
                CompletableFuture.delayedExecutor(
                    after.toNanos(),
                    TimeUnit.NANOSECONDS,
                    work -> Thread.ofVirtual().name("pty-drop-later").start(work)));
  }

  /** An ended drop's answer, kept for a resume by its person in its workspace. */
  private record Kept(String person, String container, PtyMessage answer) {}

  private final Duration resumable;
  private final Later later;
  private final Map<String, DropTransfer> transfers = new HashMap<>();
  private final Map<String, Kept> kept = new LinkedHashMap<>();
  private final SecureRandom random = new SecureRandom();

  DropSlots(Duration resumable, Later later) {
    this.resumable = resumable;
    this.later = later;
  }

  /**
   * A new transfer of {@code person}'s into {@code container}, served on {@code in}: refused busy.
   */
  DropTransfer admit(String person, String container, ReadableByteChannel in) throws Drop.Refused {
    synchronized (transfers) {
      if (transfers.size() >= UNDER_WAY) {
        throw new Drop.Refused(
            FilesRefusal.BUSY,
            "The runner has "
                + UNDER_WAY
                + " drops under way, the most it takes; try again in a moment.");
      }
      if (transfers.values().stream().filter(drop -> drop.person().equals(person)).count()
          >= PER_PERSON) {
        throw new Drop.Refused(
            FilesRefusal.BUSY,
            "You have "
                + PER_PERSON
                + " drops under way, the most one person may; drop again once one has ended.");
      }
      var transfer =
          new DropTransfer(HexFormat.of().formatHex(token()), person, container, in, later);
      transfers.put(transfer.id(), transfer);
      return transfer;
    }
  }

  /**
   * Transfer {@code id} as a resume on {@code in} by {@code person} in {@code container} finds it:
   * ended, still served, or served on {@code in} now; one not theirs, or gone, ended as not
   * resumable.
   */
  DropTransfer.Claim claim(String id, String person, String container, ReadableByteChannel in) {
    synchronized (transfers) {
      var transfer = transfers.get(id);
      if (transfer != null && transfer.of(person, container)) {
        return transfer.claim(in);
      }
      var answer = kept.get(id);
      if (answer != null
          && answer.person().equals(person)
          && answer.container().equals(container)) {
        return new DropTransfer.Claim.Ended(answer.answer());
      }
      return new DropTransfer.Claim.Ended(
          new Drop.Refused(FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE).frame());
    }
  }

  /**
   * Ends {@code transfer} with {@code answer}, which alone is kept for a resume, for {@link
   * #resumable} among its person's last {@link #PER_PERSON}, older ones forgotten.
   */
  void settle(DropTransfer transfer, PtyMessage answer) {
    var id = transfer.id();
    synchronized (transfers) {
      transfers.remove(id, transfer);
      transfer.end();
      kept.put(id, new Kept(transfer.person(), transfer.container(), answer));
      var theirs =
          kept.entrySet().stream()
              .filter(one -> one.getValue().person().equals(transfer.person()))
              .map(Map.Entry::getKey)
              .toList();
      theirs.subList(0, theirs.size() - Math.min(theirs.size(), PER_PERSON)).forEach(kept::remove);
    }
    later.after(resumable, () -> forgetAnswer(id));
  }

  /**
   * Parks {@code transfer} for its person to resume, {@code expired} run once it waited too long:
   * it may run before this returns, and still finds the transfer parked ({@link
   * DropTransfer#parked()}).
   */
  void park(DropTransfer transfer, Runnable expired) {
    transfer.parked(later.after(resumable, expired));
  }

  /**
   * The drop {@code transfer}, still parked, held, now that it waited too long: it is forgotten;
   * null when it is no longer parked.
   */
  Drop expire(DropTransfer transfer) {
    synchronized (transfers) {
      if (transfers.get(transfer.id()) != transfer || !transfer.parked()) {
        return null;
      }
      transfers.remove(transfer.id());
      return transfer.end();
    }
  }

  /** Forgets {@code transfer}, keeping no answer, whoever waits to take it over let in. */
  void forget(DropTransfer transfer) {
    synchronized (transfers) {
      transfers.remove(transfer.id(), transfer);
      transfer.end();
    }
  }

  /** How many drops the host has under way, waiting ones among them. */
  int underWay() {
    synchronized (transfers) {
      return transfers.size();
    }
  }

  private void forgetAnswer(String id) {
    synchronized (transfers) {
      kept.remove(id);
    }
  }

  private byte[] token() {
    var bytes = new byte[16];
    random.nextBytes(bytes);
    return bytes;
  }
}
