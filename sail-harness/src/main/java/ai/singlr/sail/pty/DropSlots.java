/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.nio.channels.ReadableByteChannel;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

/**
 * The host's drop transfers against the bounds {@link Drops} names: admitted while the host has
 * fewer than {@link Drops#UNDER_WAY} under way and their person fewer than {@link
 * Drops#PER_PERSON}, the ones waiting to be resumed among them; found again only by their person in
 * their workspace; a parked one cut once it waited {@code resumable}; an ended one's answer kept
 * for {@code resumable}, a person's last {@link Drops#PER_PERSON} alone. Admitting, finding and
 * cutting are each one step under its monitor, so a resume and an expiry never both take one.
 */
final class DropSlots {

  private final Duration resumable;
  private final Map<String, DropTransfer> transfers = new HashMap<>();
  private final SecureRandom random = new SecureRandom();
  private long endings;

  DropSlots(Duration resumable) {
    this.resumable = resumable;
  }

  /**
   * A new transfer of {@code person}'s into {@code container}, served on {@code in}: refused busy.
   */
  DropTransfer admit(String person, String container, ReadableByteChannel in) throws Drop.Refused {
    synchronized (transfers) {
      var under = transfers.values().stream().filter(DropTransfer::underWay).toList();
      if (under.size() >= Drops.UNDER_WAY) {
        throw new Drop.Refused(
            FilesRefusal.BUSY,
            "The runner has "
                + Drops.UNDER_WAY
                + " drops under way, the most it takes; try again in a moment.");
      }
      if (under.stream().filter(drop -> drop.person().equals(person)).count() >= Drops.PER_PERSON) {
        throw new Drop.Refused(
            FilesRefusal.BUSY,
            "You have "
                + Drops.PER_PERSON
                + " drops under way, the most one person may; drop again once one has ended.");
      }
      var transfer = new DropTransfer(HexFormat.of().formatHex(token()), person, container, in);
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
      if (transfer == null || !transfer.of(person, container)) {
        return new DropTransfer.Claim.Ended(
            new Drop.Refused(FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE).frame());
      }
      return transfer.claim(in);
    }
  }

  /**
   * Ends {@code transfer} with {@code answer}, kept for a resume for {@link #resumable} among its
   * person's last {@link Drops#PER_PERSON}, older ones forgotten.
   */
  void settle(DropTransfer transfer, PtyMessage answer) {
    synchronized (transfers) {
      transfer.end(answer, ++endings);
      transfers.values().stream()
          .filter(kept -> !kept.underWay() && kept.person().equals(transfer.person()))
          .sorted(Comparator.comparingLong(DropTransfer::order).reversed())
          .skip(Drops.PER_PERSON)
          .toList()
          .forEach(evicted -> transfers.remove(evicted.id()));
    }
    later(resumable, () -> forget(transfer));
  }

  /**
   * Parks {@code transfer} for its person to resume, {@code expired} run once it waited too long.
   */
  void park(DropTransfer transfer, Runnable expired) {
    transfer.park(later(resumable, expired));
  }

  /** Whether {@code transfer}, still parked, is cut now as it waited too long: forgotten if so. */
  boolean expire(DropTransfer transfer) {
    synchronized (transfers) {
      if (transfers.get(transfer.id()) != transfer || !transfer.parked()) {
        return false;
      }
      transfers.remove(transfer.id());
      return true;
    }
  }

  /** Forgets {@code transfer}, whoever waits to take it over let in. */
  void forget(DropTransfer transfer) {
    synchronized (transfers) {
      transfers.remove(transfer.id(), transfer);
      transfer.letGo();
    }
  }

  /** How many drops the host has under way, waiting ones among them. */
  int underWay() {
    synchronized (transfers) {
      return (int) transfers.values().stream().filter(DropTransfer::underWay).count();
    }
  }

  /** Runs {@code then} once {@code after} has passed. */
  static CompletableFuture<Void> later(Duration after, Runnable then) {
    return CompletableFuture.runAsync(
        then, CompletableFuture.delayedExecutor(after.toNanos(), TimeUnit.NANOSECONDS));
  }

  private byte[] token() {
    var bytes = new byte[16];
    random.nextBytes(bytes);
    return bytes;
  }
}
