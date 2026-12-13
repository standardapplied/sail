/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ComputerStore;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.stream.Stream;

/**
 * What {@link ComputerLifecycle} keeps between its passes, of the threads it still tends alone:
 * when it last found something in each computer, when it last looked at a kept one, which it missed
 * once, and the failures it logged, so a lasting one is logged again each {@link
 * ComputerRules#LOG_AGAIN} and never for ever hidden.
 */
final class ComputerMemory {

  private final InstantSource clock;
  private final Instant started;
  private final Map<String, Instant> lastHeld = new ConcurrentHashMap<>();
  private final Map<String, Instant> lastKept = new ConcurrentHashMap<>();
  private final Map<String, Instant> said = new ConcurrentHashMap<>();
  private final Set<String> missing = ConcurrentHashMap.newKeySet();

  /** {@code clock} is read once here as this process's start, which an idle time counts from. */
  ComputerMemory(InstantSource clock) {
    this.clock = Objects.requireNonNull(clock, "clock");
    this.started = clock.instant();
  }

  /** Forgets every thread but {@code tended}, and log lines long since said. */
  void forgetAllBut(Set<String> tended) {
    lastHeld.keySet().retainAll(tended);
    lastKept.keySet().retainAll(tended);
    missing.retainAll(tended);
    var stale = clock.instant().minus(ComputerRules.LOG_AGAIN);
    said.values().removeIf(at -> at.isBefore(stale));
  }

  /** Something acts in thread {@code threadId}'s computer at {@code now}. */
  void held(String threadId, Instant now) {
    lastHeld.put(threadId, now);
  }

  /**
   * The latest of: the computer entering its state, its thread's last turn ending, this process
   * starting, and something last found in it.
   */
  Instant idleSince(ComputerStore.Tended tended) {
    return Stream.of(
            tended.computer().since(), tended.lastTurn(), started, lastHeld.get(tended.threadId()))
        .filter(Objects::nonNull)
        .max(Instant::compareTo)
        .orElseThrow();
  }

  /** Thread {@code threadId}'s computer is looked at to be retired at {@code now}. */
  void retiring(String threadId, Instant now) {
    lastKept.put(threadId, now);
  }

  /**
   * Whether thread {@code threadId}'s computer, {@code kept} or not, is retired now: never kept, or
   * kept and last looked at {@link ComputerRules#KEPT_RECHECK} ago or more.
   */
  boolean mayRetire(String threadId, boolean kept, Instant now) {
    var looked = lastKept.get(threadId);
    return !kept || looked == null || !looked.plus(ComputerRules.KEPT_RECHECK).isAfter(now);
  }

  /** Thread {@code threadId}'s computer was missed: whether this is its first miss running. */
  boolean missedFirst(String threadId) {
    if (missing.add(threadId)) {
      return true;
    }
    missing.remove(threadId);
    return false;
  }

  /** Thread {@code threadId}'s computer was found, so a miss before counts for nothing. */
  void found(String threadId) {
    missing.remove(threadId);
  }

  /** Logs {@code threadId} then {@code line}, again only once it has not been for a while. */
  void logAgain(String threadId, String line) {
    var now = clock.instant();
    var key = threadId + line;
    var before = said.get(key);
    if (before == null || !before.plus(ComputerRules.LOG_AGAIN).isAfter(now)) {
      said.put(key, now);
      System.err.println("  [thread-computers] " + threadId + ": " + line);
    }
  }
}
